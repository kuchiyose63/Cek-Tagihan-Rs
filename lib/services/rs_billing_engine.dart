import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

const String kDefaultOneDriveUrl =
    'https://1drv.ms/x/c/1dad02d2a57f3e53/IQB7c0jDcuZcRrDN-KQv-fG_AVaq4_ye-K0N5imLnxwBXv0?e=PrrPJY';

class FollowUpNote {
  final int? id;
  final String kodeRs;
  final String statusFollowup;
  final String janjiBayarDate;
  final String catatan;
  final String createdAt;

  FollowUpNote({
    this.id,
    required this.kodeRs,
    required this.statusFollowup,
    required this.janjiBayarDate,
    required this.catatan,
    required this.createdAt,
  });
}

class BelumTuntasItem {
  final String kode;
  final String nama;
  final String kodeUpline;
  final String namaPemilik;
  final String jadwal;
  final String keterangan;
  final String tglAktivitas;
  final int limitSaldo;
  final int saldo;
  final int tagihan;
  final bool isAktif;
  final bool isSuspend;
  final List<String> phones;
  final List<String> rawHeaders;
  final List<String> rawValues;
  final FollowUpNote? latestNote;
  final bool isInRekap;

  BelumTuntasItem({
    required this.kode,
    required this.nama,
    required this.kodeUpline,
    required this.namaPemilik,
    required this.jadwal,
    required this.keterangan,
    required this.tglAktivitas,
    required this.limitSaldo,
    required this.saldo,
    required this.tagihan,
    required this.isAktif,
    required this.isSuspend,
    this.phones = const [],
    this.rawHeaders = const [],
    this.rawValues = const [],
    this.latestNote,
    this.isInRekap = false,
  });

  String get statusAkunLabel => isAktif ? 'AKTIF' : 'NONAKTIF';

  Map<String, String> get allColumnsMap {
    final map = <String, String>{};
    for (int i = 0; i < rawHeaders.length; i++) {
      final key = rawHeaders[i].trim().isEmpty
          ? 'Kolom ${i + 1}'
          : rawHeaders[i].trim();
      final val = i < rawValues.length ? rawValues[i].trim() : '';
      map[key] = val;
    }
    return map;
  }
}

class ParsedBelumTuntasTable {
  final String sourceSheet;
  final List<String> headers;
  final List<List<String>> rows;
  final Map<String, List<String>> extraPhoneMap;

  ParsedBelumTuntasTable({
    required this.sourceSheet,
    required this.headers,
    required this.rows,
    this.extraPhoneMap = const {},
  });
}

class BillingDbHelper {
  static final BillingDbHelper instance = BillingDbHelper._init();
  static Database? _database;

  BillingDbHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'belum_tuntas_v1.db');
    _database = await openDatabase(
      path,
      version: 1,
      onCreate: _createDB,
    );
    return _database!;
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS belum_tuntas_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode TEXT NOT NULL,
        nama TEXT NOT NULL,
        kode_upline TEXT NOT NULL,
        nama_pemilik TEXT NOT NULL,
        jadwal TEXT NOT NULL,
        keterangan TEXT NOT NULL,
        tgl_aktivitas TEXT NOT NULL,
        limit_saldo INTEGER NOT NULL DEFAULT 0,
        saldo INTEGER NOT NULL DEFAULT 0,
        tagihan INTEGER NOT NULL DEFAULT 0,
        is_aktif INTEGER NOT NULL DEFAULT 1,
        is_suspend INTEGER NOT NULL DEFAULT 0,
        phones_json TEXT NOT NULL DEFAULT '[]',
        raw_values_json TEXT NOT NULL DEFAULT '[]'
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS reseller_notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        status_followup TEXT NOT NULL,
        janji_bayar_date TEXT NOT NULL,
        catatan TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS rekap_items (
        kode_rs TEXT PRIMARY KEY,
        added_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  // ==========================================================================
  // PENGATURAN LINK ONEDRIVE & METADATA KOLOM
  // ==========================================================================
  Future<String> getSetting(String key, {String defaultValue = ''}) async {
    final db = await instance.database;
    final rows = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return defaultValue;
    return rows.first['value'].toString();
  }

  Future<void> setSetting(String key, String value) async {
    final db = await instance.database;
    await db.insert(
      'app_settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<String> getOneDriveUrl() async {
    final saved = await getSetting('onedrive_url');
    return saved.trim().isEmpty ? kDefaultOneDriveUrl : saved.trim();
  }

  Future<void> saveOneDriveUrl(String url) async {
    await setSetting('onedrive_url', url.trim());
  }

  Future<List<String>> getSavedHeaders() async {
    final raw = await getSetting('belum_tuntas_headers');
    if (raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded.map((e) => e.toString()).toList();
    } catch (_) {
      return [];
    }
  }

  // ==========================================================================
  // DOWNLOAD OTOMATIS FILE EXCEL (.XLSX) DARI LINK PUBLIK ONEDRIVE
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
      for (int hop = 0; hop < 12; hop++) {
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
        final b64 = base64Url
            .encode(utf8.encode(cleanUrl))
            .replaceAll('=', '');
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

      // Ubah /edit.aspx, /view.aspx, atau /redir menjadi endpoint download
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

      // Tambahkan parameter download=1 langsung ke URL awal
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
            String rawFound = m.groupCount >= 1 ? (m.group(1) ?? '') : (m.group(0) ?? '');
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
        '1. Koneksi internet aktif.\n'
        '2. Link OneDrive disetel ke "Anyone with the link can view" (Siapa saja yang memiliki tautan dapat melihat).',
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
  // EKSTRAKSI KHUSUS TABEL "BELUM TUNTAS" (DI BAWAH TABEL JADWAL)
  // ==========================================================================
  static ParsedBelumTuntasTable extractBelumTuntasTable(
    Map<String, List<List<String>>> sheetsMap,
  ) {
    // Jika workbook juga memiliki sheet PENGIRIM, kumpulkan nomor HP sebagai bonus
    final Map<String, List<String>> extraPhoneMap = {};
    for (final entry in sheetsMap.entries) {
      final sUpper = entry.key.toUpperCase();
      final preview = entry.value.take(4).map((r) => r.join(' ')).join(' ').toUpperCase();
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
      final nonEmpty = row.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
      if (nonEmpty.isEmpty || nonEmpty.length > 4) return false;
      final joined = nonEmpty.join(' ').toUpperCase();
      return joined.contains('BELUM TUNTAS');
    }

    bool isSummaryOrTotalRow(List<String> row) {
      final nonEmpty = row.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
      if (nonEmpty.isEmpty) return true;
      final firstTwo = nonEmpty.take(2).join(' ').toUpperCase();
      return firstTwo == 'TOTAL' ||
          firstTwo.startsWith('TOTAL ') ||
          firstTwo.startsWith('JUMLAH ') ||
          firstTwo.startsWith('GRAND TOTAL');
    }

    // 1. Cari baris judul/marker "BELUM TUNTAS" di semua sheet (misal di bawah Tabel Jadwal)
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
        // Trim kolom kosong di ujung kanan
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

    // 2. Fallback: Jika ada sheet yang memang bernama "Belum Tuntas" tanpa banner di atasnya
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

    throw Exception(
      'Tabel "BELUM TUNTAS" tidak ditemukan di dalam file.\n'
      'Pastikan di dalam sheet terdapat judul bagian bertuliskan "BELUM TUNTAS" tepat di atas baris nama kolom tabelnya.',
    );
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

  static bool _isTruthy(String val) {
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

  String _cell(List<String> row, int idx) {
    if (idx < 0 || idx >= row.length) return '';
    return row[idx].trim();
  }

  String _nowTimestamp() {
    final now = DateTime.now();
    final d = now.day.toString().padLeft(2, '0');
    final m = now.month.toString().padLeft(2, '0');
    final h = now.hour.toString().padLeft(2, '0');
    final min = now.minute.toString().padLeft(2, '0');
    return '$d/$m/${now.year} $h.$min';
  }

  // ==========================================================================
  // IMPOR 1 PINTU: HANYA TABEL BELUM TUNTAS (DARI ONEDRIVE MAUPUN FILE LOKAL)
  // ==========================================================================
  Future<String> importBelumTuntasWorkbook(
    Map<String, List<List<String>>> sheetsMap, {
    String sourceLabel = 'Excel',
  }) async {
    final parsed = extractBelumTuntasTable(sheetsMap);
    final headers = parsed.headers;
    final lowerHeaders = headers.map((h) => h.toLowerCase().trim()).toList();

    int idxKode = lowerHeaders.indexWhere((h) =>
        h == 'id' ||
        h == 'kode' ||
        h == 'kode rs' ||
        h == 'kode reseller' ||
        h == 'id rs' ||
        h == 'id reseller');
    int idxNama = lowerHeaders.indexWhere((h) =>
        h == 'nama toko' ||
        h == 'nama reseller' ||
        h == 'nnama reseller' ||
        h == 'nama rs' ||
        h == 'nama' ||
        (h.contains('nama') && !h.contains('pemilik') && !h.contains('penjab')));
    int idxUpline = lowerHeaders.indexWhere((h) => h.contains('upline'));
    int idxPemilik = lowerHeaders.indexWhere((h) =>
        h.contains('penjab') || h.contains('pemilik') || h.contains('pic'));
    int idxJadwal = lowerHeaders.indexWhere((h) =>
        h.contains('jadwal') || h.contains('kategori') || h.contains('hari'));
    int idxKet = lowerHeaders.indexWhere((h) =>
        h.contains('keterangan') || h == 'ket' || h.contains('status'));
    int idxSuspend =
        lowerHeaders.indexWhere((h) => h == 'sus' || h.contains('suspend'));
    int idxAktif = lowerHeaders.indexWhere((h) => h == 'aktif');
    int idxAktivitas = lowerHeaders.indexWhere((h) =>
        h.contains('aktivitas') ||
        h.contains('aktif terakhir') ||
        h.contains('jatuh tempo') ||
        h.contains('tgl') ||
        h.contains('tanggal'));
    int idxLimit = lowerHeaders.indexWhere((h) => h.contains('limit'));
    int idxSaldo = lowerHeaders.indexWhere((h) =>
        h == 'saldo' ||
        h.contains('sisa saldo') ||
        h.contains('sisa deposit'));
    int idxTagihan = lowerHeaders.indexWhere((h) =>
        h.contains('tagihan') ||
        h.contains('nominal') ||
        h.contains('piutang') ||
        h.contains('hutang'));
    int idxPhone = lowerHeaders.indexWhere((h) =>
        h.contains('hp') ||
        h.contains('wa') ||
        h.contains('telp') ||
        h.contains('nomor') ||
        h.contains('pengirim') ||
        h.contains('kontak'));

    final db = await instance.database;
    int importedCount = 0;

    await setSetting('belum_tuntas_headers', jsonEncode(headers));

    await db.transaction((txn) async {
      await txn.delete('belum_tuntas_items');
      final batch = txn.batch();

      for (int i = 0; i < parsed.rows.length; i++) {
        final row = parsed.rows[i];
        String kode = _cell(row, idxKode).toUpperCase();
        String nama = _cell(row, idxNama);

        // Jika kolom ID tidak terdeteksi oleh nama header, cari sel pertama berbentuk kode RS (misal BEP1234)
        if (kode.isEmpty) {
          for (int c = 0; c < row.length; c++) {
            final v = row[c].trim().toUpperCase();
            if (RegExp(r'^[A-Z]{2,6}\d{2,8}$').hasMatch(v)) {
              kode = v;
              if (nama.isEmpty && c + 1 < row.length) {
                nama = row[c + 1].trim();
              }
              break;
            }
          }
        }

        if (kode.isEmpty && nama.isEmpty) continue;
        if (kode.isEmpty) kode = 'ROW-${i + 1}';

        final upline = _cell(row, idxUpline).toUpperCase();
        final pemilik = _cell(row, idxPemilik);
        final jadwal = _cell(row, idxJadwal);
        final ket = _cell(row, idxKet);

        bool isSuspend =
            idxSuspend >= 0 ? _isTruthy(_cell(row, idxSuspend)) : false;
        bool isAktif =
            idxAktif >= 0 ? _isTruthy(_cell(row, idxAktif)) : true;
        if (ket.toUpperCase().contains('SUSPEND')) isSuspend = true;
        if (ket.toUpperCase().contains('NONAKTIF') ||
            ket.toUpperCase().contains('NON AKTIF')) {
          isAktif = false;
        }

        final rawTgl = _cell(row, idxAktivitas);
        final dtTgl = parseOtomaxDate(rawTgl);
        final displayTgl = formatDisplayDate(rawTgl, dtTgl);

        final limitSaldo =
            idxLimit >= 0 ? parseOtomaxNumber(_cell(row, idxLimit)) : 0;

        int saldo = 0;
        int tagihan = 0;
        if (idxSaldo >= 0) {
          saldo = parseOtomaxNumber(_cell(row, idxSaldo));
          tagihan = saldo < 0 ? saldo.abs() : 0;
        }
        if (idxTagihan >= 0) {
          final nom = parseOtomaxNumber(_cell(row, idxTagihan));
          if (nom != 0) {
            tagihan = nom.abs();
            if (idxSaldo == -1) saldo = -tagihan;
          }
        }

        // Jika saldo & tagihan tidak terdeteksi lewat nama kolom, ambil angka negatif terbesar di baris tsb
        if (idxSaldo == -1 && idxTagihan == -1) {
          for (final cell in row) {
            final numVal = parseOtomaxNumber(cell);
            if (numVal < 0) {
              saldo = numVal;
              tagihan = numVal.abs();
              break;
            }
          }
        }

        final List<String> phones = [];
        if (idxPhone >= 0) {
          final p = normalizePhone(_cell(row, idxPhone));
          if (p.startsWith('08') && p.length >= 9) {
            phones.add(p);
          }
        }
        if (parsed.extraPhoneMap.containsKey(kode)) {
          for (final p in parsed.extraPhoneMap[kode]!) {
            if (!phones.contains(p)) phones.add(p);
          }
        }

        batch.insert('belum_tuntas_items', {
          'kode': kode,
          'nama': nama,
          'kode_upline': upline,
          'nama_pemilik': pemilik,
          'jadwal': jadwal,
          'keterangan': ket,
          'tgl_aktivitas': displayTgl,
          'limit_saldo': limitSaldo,
          'saldo': saldo,
          'tagihan': tagihan,
          'is_aktif': isAktif ? 1 : 0,
          'is_suspend': isSuspend ? 1 : 0,
          'phones_json': jsonEncode(phones),
          'raw_values_json': jsonEncode(row),
        });
        importedCount++;
      }

      await batch.commit(noResult: true);
    });

    if (importedCount == 0) {
      throw Exception(
        '0 baris data terbaca pada tabel "BELUM TUNTAS" di sheet "${parsed.sourceSheet}".',
      );
    }

    return 'Berhasil mengambil $importedCount data dari tabel BELUM TUNTAS ($sourceLabel • Sheet: ${parsed.sourceSheet}).\n'
        'Kolom terbaca (${headers.length}): ${headers.join(", ")}';
  }

  // ==========================================================================
  // CATATAN FOLLOW-UP & JANJI BAYAR + PILIHAN REKAP FOLLOW-UP
  // ==========================================================================
  Future<void> addFollowUpNote({
    required String kodeRs,
    required String statusFollowup,
    required String janjiBayarDate,
    required String catatan,
    bool alsoAddToRekap = true,
  }) async {
    final db = await instance.database;
    final upperKode = kodeRs.toUpperCase();
    final timestamp = _nowTimestamp();

    await db.insert('reseller_notes', {
      'kode_rs': upperKode,
      'status_followup': statusFollowup,
      'janji_bayar_date': janjiBayarDate,
      'catatan': catatan,
      'created_at': timestamp,
    });

    if (alsoAddToRekap) {
      await db.insert(
        'rekap_items',
        {'kode_rs': upperKode, 'added_at': timestamp},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  Future<void> deleteFollowUpNote(int id) async {
    final db = await instance.database;
    await db.delete('reseller_notes', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> setRekapStatus(String kodeRs, bool inRekap) async {
    final db = await instance.database;
    final upper = kodeRs.toUpperCase();
    if (inRekap) {
      await db.insert(
        'rekap_items',
        {'kode_rs': upper, 'added_at': _nowTimestamp()},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } else {
      await db.delete('rekap_items', where: 'kode_rs = ?', whereArgs: [upper]);
    }
  }

  Future<void> addMultipleToRekap(Iterable<String> kodeList) async {
    final db = await instance.database;
    final timestamp = _nowTimestamp();
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final kode in kodeList) {
        final upper = kode.trim().toUpperCase();
        if (upper.isEmpty) continue;
        batch.insert(
          'rekap_items',
          {'kode_rs': upper, 'added_at': timestamp},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> clearRekapItems() async {
    final db = await instance.database;
    await db.delete('rekap_items');
  }

  Future<List<FollowUpNote>> getNotesForRs(String kodeRs) async {
    final db = await instance.database;
    final maps = await db.query(
      'reseller_notes',
      where: 'kode_rs = ?',
      whereArgs: [kodeRs.toUpperCase()],
      orderBy: 'id DESC',
    );
    return maps
        .map((m) => FollowUpNote(
              id: m['id'] as int?,
              kodeRs: m['kode_rs'].toString(),
              statusFollowup: m['status_followup'].toString(),
              janjiBayarDate: m['janji_bayar_date'].toString(),
              catatan: m['catatan'].toString(),
              createdAt: m['created_at'].toString(),
            ))
        .toList();
  }

  Future<List<BelumTuntasItem>> getAllBelumTuntasItems() async {
    final db = await instance.database;
    final headers = await getSavedHeaders();
    final rows = await db.query('belum_tuntas_items', orderBy: 'id ASC');
    final noteRows = await db.query('reseller_notes', orderBy: 'id DESC');
    final rekapRows = await db.query('rekap_items');

    final Set<String> rekapSet = {
      for (final row in rekapRows) row['kode_rs'].toString().toUpperCase()
    };

    final Map<String, FollowUpNote> latestNoteMap = {};
    for (final n in noteRows) {
      final k = n['kode_rs'].toString().toUpperCase();
      if (!latestNoteMap.containsKey(k)) {
        latestNoteMap[k] = FollowUpNote(
          id: n['id'] as int?,
          kodeRs: k,
          statusFollowup: n['status_followup'].toString(),
          janjiBayarDate: n['janji_bayar_date'].toString(),
          catatan: n['catatan'].toString(),
          createdAt: n['created_at'].toString(),
        );
      }
    }

    return rows.map((r) {
      final kode = r['kode'].toString().toUpperCase();
      List<String> phones = [];
      try {
        phones = (jsonDecode(r['phones_json'].toString()) as List<dynamic>)
            .map((e) => e.toString())
            .toList();
      } catch (_) {}

      List<String> rawVals = [];
      try {
        rawVals = (jsonDecode(r['raw_values_json'].toString()) as List<dynamic>)
            .map((e) => e.toString())
            .toList();
      } catch (_) {}

      return BelumTuntasItem(
        kode: kode,
        nama: r['nama'].toString(),
        kodeUpline: r['kode_upline'].toString(),
        namaPemilik: r['nama_pemilik'].toString(),
        jadwal: r['jadwal'].toString(),
        keterangan: r['keterangan'].toString(),
        tglAktivitas: r['tgl_aktivitas'].toString(),
        limitSaldo: (r['limit_saldo'] as int?) ?? 0,
        saldo: (r['saldo'] as int?) ?? 0,
        tagihan: (r['tagihan'] as int?) ?? 0,
        isAktif: (r['is_aktif'] as int?) == 1,
        isSuspend: (r['is_suspend'] as int?) == 1,
        phones: phones,
        rawHeaders: headers,
        rawValues: rawVals,
        latestNote: latestNoteMap[kode],
        isInRekap: rekapSet.contains(kode),
      );
    }).toList();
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

    // Baris 1: Marker bagian "BELUM TUNTAS" agar 100% langsung terbaca saat impor ulang
    sheetBuf.writeln(
        '<row r="1"><c r="A1" t="inlineStr" s="1"><is><t>BELUM TUNTAS</t></is></c></row>');

    // Baris 2: Nama Kolom Persis Seperti File Asli
    sheetBuf.write('<row r="2">');
    for (int c = 0; c < effectiveHeaders.length; c++) {
      final ref = '${_colIndexToLetters(c)}2';
      final val = _escapeXml(effectiveHeaders[c]);
      sheetBuf.write(
          '<c r="$ref" t="inlineStr" s="1"><is><t xml:space="preserve">$val</t></is></c>');
    }
    sheetBuf.writeln('</row>');

    // Baris 3..N: Data Persis Seperti Tabel Belum Tuntas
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

// ============================================================================
// EKSPOR REKAP FOLLOW-UP KE JPG & PDF MULTI-HALAMAN (OFFLINE)
// ============================================================================
class RekapExportBundle {
  final List<Uint8List> pngPages;
  final List<Uint8List> jpegPages;
  final Uint8List pdfBytes;
  final String fileBaseName;

  RekapExportBundle({
    required this.pngPages,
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
    return 'Rekap_BelumTuntas_${now.year}$m${d}_$h$min';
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

  static Future<RekapExportBundle> generateReport(
      List<BelumTuntasItem> items) async {
    const double margin = 44.0;
    const double tableWidth = pageWidth - (margin * 2);
    const double colNoW = 56.0;
    const double colRsW = 340.0;
    const double colTagihanW = 200.0;
    const double colStatusW = 250.0;
    const double colKetW =
        tableWidth - colNoW - colRsW - colTagihanW - colStatusW;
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
          ? '$statusTags\nPenjab/Pemilik: ${rs.namaPemilik}'
          : statusTags;

      final tagihanMain = rs.tagihan > 0
          ? _formatRp(rs.tagihan)
          : 'Saldo: ${_formatRp(rs.saldo)}';
      final tagihanSub = rs.jadwal.isNotEmpty
          ? 'Jadwal: ${rs.jadwal}'
          : (rs.tglAktivitas.isNotEmpty ? 'Aktif: ${rs.tglAktivitas}' : '-');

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
        color: const Color(0xFF475569),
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
    final List<Uint8List> pngPages = [];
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
        'REKAP TAGIHAN BELUM TUNTAS',
        maxWidth: 1050,
        fontSize: 28,
        fontWeight: FontWeight.bold,
        color: Colors.white,
      );
      tpBannerTitle.paint(canvas, const Offset(margin + 24, margin + 18));

      final tpBannerSub = _makePainter(
        'Cek Tagihan Belum Tuntas  •  Dicetak: $printedAt',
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
          'Total Tagihan: ${_formatRp(totalTagihan)}',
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
        'Cek Tagihan Belum Tuntas • New Label Store Dev',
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
      final pngData = await uiImage.toByteData(format: ui.ImageByteFormat.png);
      final byteData =
          await uiImage.toByteData(format: ui.ImageByteFormat.rawRgba);
      uiImage.dispose();

      if (pngData == null || byteData == null) {
        throw Exception('Gagal merender gambar halaman ${pIdx + 1}.');
      }

      pngPages.add(pngData.buffer.asUint8List());
      final rgbaBytes = byteData.buffer.asUint8List();

      final int pixelCount = pageWidth * pageHeight;
      final rgbBytes = Uint8List(pixelCount * 3);
      for (int p = 0, q = 0; p < rgbaBytes.length; p += 4, q += 3) {
        rgbBytes[q] = rgbaBytes[p];
        rgbBytes[q + 1] = rgbaBytes[p + 1];
        rgbBytes[q + 2] = rgbaBytes[p + 2];
      }
      rawRgbPages.add(rgbBytes);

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
      pngPages: pngPages,
      jpegPages: jpegPages,
      pdfBytes: pdfBytes,
      fileBaseName: _buildFileBaseName(),
    );
  }
}

class _PreparedRow {
  final int number;
  final BelumTuntasItem rs;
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

    final sortedSyms = lengths.keys.toList()
      ..sort((a, b) {
        final cmp = (freqs[b] ?? 0).compareTo(freqs[a] ?? 0);
        return cmp != 0 ? cmp : a.compareTo(b);
      });

    for (final s in sortedSyms) {
      if ((lengths[s] ?? 0) > 16) lengths[s] = 16;
    }

    int kraftSum() =>
        lengths.values.fold<int>(0, (acc, len) => acc + (1 << (16 - len)));

    while (kraftSum() >= 65536) {
      for (int i = sortedSyms.length - 1; i >= 0; i--) {
        final s = sortedSyms[i];
        if ((lengths[s] ?? 0) < 16) {
          lengths[s] = (lengths[s] ?? 0) + 1;
          break;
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

  static void _fdct8x8(
      Float64List block, Int32List quantZigzag, Int32List outZigzag) {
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
    final int scaleFactor =
        quality < 50 ? (5000 ~/ quality) : (200 - quality * 2);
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

    final List<Int32List> yBlocks =
        List.generate(totalBlocks, (_) => Int32List(64));
    final List<Int32List> uBlocks =
        List.generate(totalBlocks, (_) => Int32List(64));
    final List<Int32List> vBlocks =
        List.generate(totalBlocks, (_) => Int32List(64));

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

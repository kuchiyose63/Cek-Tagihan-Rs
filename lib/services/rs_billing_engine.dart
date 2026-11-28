import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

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

class ResellerSummary {
  final String kode;
  final bool isAktif;
  final bool isSuspend;
  final String kodeUpline;
  final String nama;
  final int limitSaldo;
  final int saldo;
  final String namaPemilik;
  final String keterangan;
  final String tglAktivitas;
  final String? lastValidDepositDate;
  final int? daysSinceLastDeposit;
  final List<String> phones;
  final FollowUpNote? latestNote;
  final bool isInRekap;

  ResellerSummary({
    required this.kode,
    required this.isAktif,
    required this.isSuspend,
    required this.kodeUpline,
    required this.nama,
    required this.limitSaldo,
    required this.saldo,
    required this.namaPemilik,
    required this.keterangan,
    required this.tglAktivitas,
    this.lastValidDepositDate,
    this.daysSinceLastDeposit,
    this.phones = const [],
    this.latestNote,
    this.isInRekap = false,
  });

  String get statusAkunLabel => isAktif ? 'AKTIF' : 'NONAKTIF';

  /// Tagihan adalah saldo minus yang terpakai saat ini
  int get tagihan => saldo < 0 ? saldo.abs() : 0;

  /// Jatuh tempo jika memiliki tagihan (>0) dan deposit valid terakhir >= 7 hari
  bool get isOverdue7Days =>
      tagihan > 0 && (daysSinceLastDeposit != null && daysSinceLastDeposit! >= 7);
}

class DepositRecord {
  final int? id;
  final String kodeRs;
  final String namaRs;
  final String tanggalRaw;
  final String tanggalIso;
  final int nominal;
  final int saldoAkhir;
  final String keterangan;
  final bool isValid;

  DepositRecord({
    this.id,
    required this.kodeRs,
    this.namaRs = '',
    required this.tanggalRaw,
    required this.tanggalIso,
    required this.nominal,
    this.saldoAkhir = 0,
    required this.keterangan,
    required this.isValid,
  });
}

class PhoneRecord {
  final int? id;
  final String kodeRs;
  final String namaRs;
  final String phoneNumber;
  final String label;

  PhoneRecord({
    this.id,
    required this.kodeRs,
    this.namaRs = '',
    required this.phoneNumber,
    required this.label,
  });
}

class DatabaseStats {
  final int masterCount;
  final int depositCount;
  final int phoneCount;

  DatabaseStats({
    required this.masterCount,
    required this.depositCount,
    required this.phoneCount,
  });
}

class BillingDbHelper {
  static final BillingDbHelper instance = BillingDbHelper._init();
  static Database? _database;

  BillingDbHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'otomax_billing_v3.db');
    _database = await openDatabase(
      path,
      version: 5,
      onCreate: _createDB,
      onUpgrade: _onUpgradeDB,
    );
    return _database!;
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS resellers (
        kode TEXT PRIMARY KEY,
        status TEXT NOT NULL DEFAULT 'AKTIF',
        is_aktif INTEGER NOT NULL DEFAULT 1,
        is_suspend INTEGER NOT NULL DEFAULT 0,
        kode_upline TEXT NOT NULL,
        nama TEXT NOT NULL,
        limit_saldo INTEGER NOT NULL,
        saldo INTEGER NOT NULL,
        nama_pemilik TEXT NOT NULL,
        keterangan TEXT NOT NULL,
        tgl_aktivitas TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS deposit_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        nama_rs TEXT NOT NULL DEFAULT '',
        tanggal_raw TEXT NOT NULL,
        tanggal_iso TEXT NOT NULL,
        nominal INTEGER NOT NULL,
        saldo_akhir INTEGER NOT NULL DEFAULT 0,
        keterangan TEXT NOT NULL,
        is_valid INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS reseller_phones (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        nama_rs TEXT NOT NULL DEFAULT '',
        phone_number TEXT NOT NULL,
        label TEXT NOT NULL,
        UNIQUE(kode_rs, phone_number)
      )
    ''');

    await _createNotesTable(db);
    await _createRekapTable(db);
  }

  Future<void> _onUpgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _createNotesTable(db);
    }
    if (oldVersion < 3) {
      try {
        await db.execute(
            "ALTER TABLE deposit_history ADD COLUMN nama_rs TEXT NOT NULL DEFAULT ''");
      } catch (_) {}
      try {
        await db.execute(
            "ALTER TABLE deposit_history ADD COLUMN saldo_akhir INTEGER NOT NULL DEFAULT 0");
      } catch (_) {}
      try {
        await db.execute(
            "ALTER TABLE reseller_phones ADD COLUMN nama_rs TEXT NOT NULL DEFAULT ''");
      } catch (_) {}
    }
    if (oldVersion < 4) {
      try {
        await db.execute(
            "ALTER TABLE resellers ADD COLUMN is_aktif INTEGER NOT NULL DEFAULT 1");
      } catch (_) {}
      try {
        await db.execute(
            "ALTER TABLE resellers ADD COLUMN is_suspend INTEGER NOT NULL DEFAULT 0");
      } catch (_) {}
    }
    if (oldVersion < 5) {
      await _createRekapTable(db);
    }
  }

  Future<void> _createNotesTable(Database db) async {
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
  }

  Future<void> _createRekapTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS rekap_items (
        kode_rs TEXT PRIMARY KEY,
        added_at TEXT NOT NULL
      )
    ''');
  }

  // ==========================================================================
  // UNIVERSAL PARSER SPREADSHEET (.XLSX DIRECT XML, .XLS HTML/TEKS, .CSV)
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

  static int parseOtomaxNumber(String raw) {
    String str = raw.trim();
    if (str.isEmpty) return 0;
    str = str.replaceAll(RegExp(r'[Rr][Pp]'), '').replaceAll(' ', '');

    if (RegExp(r'^-?\d+\.\d{1,2}$').hasMatch(str)) {
      return double.tryParse(str)?.round() ?? 0;
    }
    if (RegExp(r'^-?\d+,\d{1,2}$').hasMatch(str)) {
      return double.tryParse(str.replaceAll(',', '.'))?.round() ?? 0;
    }

    str = str.replaceAll('.', '').replaceAll(',', '');
    return int.tryParse(str) ?? 0;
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
    return v == 'TRUE' || v == '1' || v == 'YA' || v == 'YES' || v == 'Y';
  }

  static bool isDepositValid(int nominal, String keterangan) {
    if (nominal <= 0) return false;
    final ket = keterangan.toLowerCase();
    const invalidKeywords = [
      'tarik',
      'ditarik',
      'batal',
      'cancel',
      'koreksi',
      'refund',
      'reversal',
    ];
    for (final kw in invalidKeywords) {
      if (ket.contains(kw)) return false;
    }
    return true;
  }

  String _cell(List<String> row, int idx) {
    if (idx < 0 || idx >= row.length) return '';
    return row[idx].trim();
  }

  int _findHeaderRowIndex(List<List<String>> rows, List<String> keywords) {
    final limit = rows.length < 10 ? rows.length : 10;
    for (int r = 0; r < limit; r++) {
      final joined = rows[r].map((c) => c.toLowerCase().trim()).join(' | ');
      for (final kw in keywords) {
        if (joined.contains(kw)) return r;
      }
    }
    return 0;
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
  // 1. IMPOR MASTER RS
  // ==========================================================================
  Future<String> importMasterRsRows(
      List<List<String>> rows, String sheetName) async {
    if (rows.length < 2) {
      throw Exception('Sheet "$sheetName" kosong atau hanya berisi judul kolom.');
    }

    final headerRowIdx = _findHeaderRowIndex(
      rows,
      ['kode reseller', 'limit saldo', 'nnama reseller', 'nama reseller'],
    );
    if (headerRowIdx + 1 >= rows.length) {
      throw Exception('Sheet "$sheetName" tidak memiliki baris data RS.');
    }

    final headers =
        rows[headerRowIdx].map((c) => c.toLowerCase().trim()).toList();

    int idxAktif = headers.indexWhere((h) => h == 'aktif');
    int idxSuspend = headers.indexWhere((h) => h == 'suspend');
    int idxStatus = headers.indexWhere((h) => h.contains('status'));
    int idxUpline = headers.indexWhere((h) => h.contains('upline'));
    int idxKode = headers.indexWhere((h) =>
        h == 'kode reseller' ||
        h == 'kode rs' ||
        h == 'kode' ||
        h == 'id reseller' ||
        h == 'id');
    int idxNama = headers.indexWhere((h) =>
        h == 'nnama reseller' ||
        h == 'nama reseller' ||
        h == 'nama rs' ||
        h == 'nama' ||
        (h.contains('nama') && !h.contains('pemilik')));
    int idxLimit = headers.indexWhere((h) => h.contains('limit'));
    int idxSaldo = headers.indexWhere((h) => h == 'saldo');
    int idxPemilik = headers.indexWhere((h) => h.contains('pemilik'));
    int idxKet = headers
        .indexWhere((h) => h.contains('keterangan') || h.contains('jadwal'));
    int idxAktivitas = headers.indexWhere((h) =>
        h.contains('aktif terakhir') ||
        h.contains('aktivitas') ||
        h.contains('tgl'));

    if (idxKode == -1) {
      idxAktif = 0;
      idxSuspend = 1;
      idxUpline = 2;
      idxKode = 3;
      idxNama = 4;
      idxLimit = 5;
      idxSaldo = 6;
      idxPemilik = 7;
      idxKet = 8;
      idxAktivitas = 9;
    }

    final db = await instance.database;
    int importedCount = 0;

    await db.transaction((txn) async {
      await txn.delete('resellers');
      final batch = txn.batch();

      for (int i = headerRowIdx + 1; i < rows.length; i++) {
        final row = rows[i];
        final kode = _cell(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        bool isAktif = true;
        bool isSuspend = false;

        if (idxAktif >= 0 || idxSuspend >= 0) {
          isAktif = idxAktif >= 0 ? _isTruthy(_cell(row, idxAktif)) : true;
          isSuspend =
              idxSuspend >= 0 ? _isTruthy(_cell(row, idxSuspend)) : false;
        } else if (idxStatus >= 0) {
          final rawStatus = _cell(row, idxStatus).toUpperCase();
          isSuspend =
              rawStatus.contains('SUSPEND') || rawStatus.contains('BLOKIR');
          isAktif = !(rawStatus.contains('NON') ||
              rawStatus.contains('TIDAK') ||
              rawStatus.contains('PASIF'));
        }

        final statusAkun = isAktif ? 'AKTIF' : 'NONAKTIF';
        final rawAktifTerakhir = _cell(row, idxAktivitas);
        final dtAktif = parseOtomaxDate(rawAktifTerakhir);
        final displayAktif = formatDisplayDate(rawAktifTerakhir, dtAktif);

        batch.insert(
          'resellers',
          {
            'kode': kode,
            'status': statusAkun,
            'is_aktif': isAktif ? 1 : 0,
            'is_suspend': isSuspend ? 1 : 0,
            'kode_upline': _cell(row, idxUpline).toUpperCase(),
            'nama': _cell(row, idxNama),
            'limit_saldo': parseOtomaxNumber(_cell(row, idxLimit)),
            'saldo': parseOtomaxNumber(_cell(row, idxSaldo)),
            'nama_pemilik': _cell(row, idxPemilik),
            'keterangan': _cell(row, idxKet),
            'tgl_aktivitas': displayAktif,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedCount++;
      }

      await batch.commit(noResult: true);
    });

    if (importedCount == 0) {
      throw Exception(
          '0 baris terbaca dari "$sheetName". Pastikan kolom "KODE RESELLER" tersedia.');
    }

    return 'Berhasil mengimpor $importedCount akun Master RS ($sheetName).';
  }

  // ==========================================================================
  // 2. IMPOR HISTORI DEPOSIT
  // ==========================================================================
  Future<String> importDepositRows(
      List<List<String>> rows, String sheetName) async {
    if (rows.length < 2) {
      throw Exception('Sheet "$sheetName" kosong.');
    }

    final headerRowIdx = _findHeaderRowIndex(
      rows,
      ['jumlah', 'saldo akhir', 'tanggal'],
    );
    if (headerRowIdx + 1 >= rows.length) {
      throw Exception('Sheet "$sheetName" tidak memiliki baris data deposit.');
    }

    final headers =
        rows[headerRowIdx].map((c) => c.toLowerCase().trim()).toList();

    int idxTgl = headers.indexWhere((h) =>
        h == 'tanggal' ||
        h.contains('tgl') ||
        h.contains('tanggal') ||
        h.contains('waktu'));
    int idxKode = headers.indexWhere((h) =>
        h == 'kode reseller' ||
        h.contains('kode') ||
        (h.contains('reseller') && !h.contains('nama')) ||
        h == 'id');
    int idxNama = headers.indexWhere((h) =>
        h == 'nama reseller' ||
        h == 'nnama reseller' ||
        h == 'nama' ||
        h.contains('nama'));
    int idxNominal = headers.indexWhere((h) =>
        h == 'jumlah' ||
        h.contains('jumlah') ||
        h.contains('nominal') ||
        h.contains('kredit') ||
        h.contains('deposit'));
    int idxSaldoAkhir =
        headers.indexWhere((h) => h.contains('saldo akhir') || h == 'saldo');
    int idxKet = headers.indexWhere((h) =>
        h == 'keterangan' ||
        h.contains('ket') ||
        h.contains('catatan') ||
        h.contains('berita'));

    if (idxTgl == -1) idxTgl = 0;
    if (idxKode == -1) idxKode = 1;
    if (idxNama == -1) idxNama = 2;
    if (idxNominal == -1) idxNominal = 3;
    if (idxSaldoAkhir == -1) idxSaldoAkhir = 4;
    if (idxKet == -1) idxKet = 5;

    final db = await instance.database;
    int totalRows = 0;
    int validRows = 0;

    await db.transaction((txn) async {
      await txn.delete('deposit_history');
      final batch = txn.batch();

      for (int i = headerRowIdx + 1; i < rows.length; i++) {
        final row = rows[i];
        final kode = _cell(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final rawDateStr = _cell(row, idxTgl);
        final parsedDt = parseOtomaxDate(rawDateStr);
        final isoStr = parsedDt != null ? parsedDt.toIso8601String() : '';
        final displayDate = formatDisplayDate(rawDateStr, parsedDt);

        final namaRs = _cell(row, idxNama);
        final nominal = parseOtomaxNumber(_cell(row, idxNominal));
        final saldoAkhir = parseOtomaxNumber(_cell(row, idxSaldoAkhir));
        final ket = _cell(row, idxKet);
        final valid = isDepositValid(nominal, ket);

        batch.insert('deposit_history', {
          'kode_rs': kode,
          'nama_rs': namaRs,
          'tanggal_raw': displayDate,
          'tanggal_iso': isoStr,
          'nominal': nominal,
          'saldo_akhir': saldoAkhir,
          'keterangan': ket,
          'is_valid': valid ? 1 : 0,
        });

        totalRows++;
        if (valid) validRows++;
      }

      await batch.commit(noResult: true);
    });

    if (totalRows == 0) {
      throw Exception('0 mutasi deposit terbaca dari "$sheetName".');
    }

    return 'Berhasil mengimpor $totalRows mutasi deposit ($validRows deposit valid, ${totalRows - validRows} ditarik/batal).';
  }

  // ==========================================================================
  // 3. IMPOR DATA PENGIRIM / NO. TELP RS
  // ==========================================================================
  Future<String> importPhoneRows(
      List<List<String>> rows, String sheetName) async {
    if (rows.length < 2) {
      throw Exception('Sheet "$sheetName" kosong.');
    }

    final headerRowIdx = _findHeaderRowIndex(
      rows,
      ['pengirim', 'tipe'],
    );
    if (headerRowIdx + 1 >= rows.length) {
      throw Exception('Sheet "$sheetName" tidak memiliki baris data pengirim.');
    }

    final headers =
        rows[headerRowIdx].map((c) => c.toLowerCase().trim()).toList();

    int idxTipe = headers.indexWhere((h) => h == 'tipe' || h.contains('jenis'));
    int idxPhone = headers.indexWhere((h) =>
        h == 'pengirim' ||
        h.contains('pengirim') ||
        h.contains('telp') ||
        h.contains('hp') ||
        h.contains('nomor') ||
        h.contains('tujuan'));
    int idxKode = headers.indexWhere((h) =>
        h == 'kode reseller' ||
        h.contains('kode') ||
        (h.contains('reseller') && !h.contains('nama')) ||
        h == 'id');
    int idxNama = headers.indexWhere((h) =>
        h == 'nama reseller' || h == 'nama' || h.contains('nama'));

    if (idxTipe == -1) idxTipe = 0;
    if (idxPhone == -1) idxPhone = 1;
    if (idxKode == -1) idxKode = 2;
    if (idxNama == -1) idxNama = 3;

    final db = await instance.database;
    int count = 0;

    await db.transaction((txn) async {
      await txn.delete('reseller_phones');
      final batch = txn.batch();

      for (int i = headerRowIdx + 1; i < rows.length; i++) {
        final row = rows[i];
        final tipe = _cell(row, idxTipe).toUpperCase();
        if (tipe == 'YM') continue;

        final kode = _cell(row, idxKode).toUpperCase();
        final rawPhone = _cell(row, idxPhone);
        final phone = normalizePhone(rawPhone);
        if (kode.isEmpty || phone.length < 9 || !phone.startsWith('08')) {
          continue;
        }

        final namaRs = _cell(row, idxNama);
        final label = tipe.isEmpty ? 'WA/SMS' : tipe;

        batch.insert(
          'reseller_phones',
          {
            'kode_rs': kode,
            'nama_rs': namaRs,
            'phone_number': phone,
            'label': label,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        count++;
      }

      await batch.commit(noResult: true);
    });

    if (count == 0) {
      throw Exception('0 nomor telepon WA/SMS terbaca dari "$sheetName".');
    }

    return 'Berhasil mengimpor $count nomor pengirim WA/SMS RS.';
  }

  // ==========================================================================
  // 4. IMPOR SEMUA SHEET SEKALIGUS DARI 1 FILE EXCEL
  // ==========================================================================
  Future<String> importAllFromWorkbook(
      Map<String, List<List<String>>> sheetsMap) async {
    final List<String> logs = [];

    for (final entry in sheetsMap.entries) {
      final nameUpper = entry.key.toUpperCase();
      final rows = entry.value;
      if (rows.length < 2) continue;

      final headerLine = rows
          .take(5)
          .map((r) => r.join(' '))
          .join(' ')
          .toUpperCase();

      if (nameUpper.contains('MASTER') ||
          (headerLine.contains('LIMIT SALDO') && headerLine.contains('SALDO'))) {
        logs.add(await importMasterRsRows(rows, entry.key));
      } else if (nameUpper.contains('MUTASI') ||
          nameUpper.contains('DEPOSIT') ||
          (headerLine.contains('JUMLAH') && headerLine.contains('TANGGAL'))) {
        logs.add(await importDepositRows(rows, entry.key));
      } else if (nameUpper.contains('PENGIRIM') ||
          headerLine.contains('PENGIRIM')) {
        logs.add(await importPhoneRows(rows, entry.key));
      }
    }

    if (logs.isEmpty) {
      throw Exception(
          'Tidak ditemukan sheet MASTER RS, MUTASI DEPOSIT, atau PENGIRIM di file ini.');
    }

    return logs.join('\n\n');
  }

  // ==========================================================================
  // 5. CATATAN FOLLOW-UP & JANJI BAYAR + PILIHAN REKAP FOLLOW-UP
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

  // ==========================================================================
  // STATISTIK & QUERY DATA GABUNGAN UNTUK 3 TAB
  // ==========================================================================
  Future<DatabaseStats> getStats() async {
    final db = await instance.database;
    final mCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM resellers')) ??
        0;
    final dCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM deposit_history')) ??
        0;
    final pCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM reseller_phones')) ??
        0;
    return DatabaseStats(
      masterCount: mCount,
      depositCount: dCount,
      phoneCount: pCount,
    );
  }

  Future<List<ResellerSummary>> getAllResellerSummaries() async {
    final db = await instance.database;
    final rsRows = await db.query('resellers', orderBy: 'saldo ASC, nama ASC');
    final depRows = await db.query(
      'deposit_history',
      where: 'is_valid = 1',
      orderBy: 'tanggal_iso DESC',
    );
    final phoneRows = await db.query('reseller_phones');
    final noteRows = await db.query('reseller_notes', orderBy: 'id DESC');
    final rekapRows = await db.query('rekap_items');

    final Set<String> rekapSet = {
      for (final row in rekapRows) row['kode_rs'].toString().toUpperCase()
    };

    final Map<String, Map<String, dynamic>> latestValidDeposit = {};
    for (final d in depRows) {
      final k = d['kode_rs'].toString();
      if (!latestValidDeposit.containsKey(k)) {
        latestValidDeposit[k] = d;
      }
    }

    final Map<String, List<String>> phoneMap = {};
    for (final p in phoneRows) {
      final k = p['kode_rs'].toString();
      phoneMap.putIfAbsent(k, () => []).add(p['phone_number'].toString());
    }

    final Map<String, FollowUpNote> latestNoteMap = {};
    for (final n in noteRows) {
      final k = n['kode_rs'].toString();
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

    final now = DateTime.now();
    final todayOnly = DateTime(now.year, now.month, now.day);

    return rsRows.map((r) {
      final kode = r['kode'].toString();
      final dep = latestValidDeposit[kode];
      String? lastDepRaw;
      int? diffDays;

      if (dep != null) {
        lastDepRaw = dep['tanggal_raw'].toString();
        final iso = dep['tanggal_iso'].toString();
        final dt = DateTime.tryParse(iso);
        if (dt != null) {
          final depDayOnly = DateTime(dt.year, dt.month, dt.day);
          diffDays = todayOnly.difference(depDayOnly).inDays;
        }
      }

      final rawStatus = (r['status'] ?? '').toString().toUpperCase();
      final isAktif = r['is_aktif'] != null
          ? (r['is_aktif'] as int) == 1
          : !rawStatus.contains('NON');
      final isSuspend = r['is_suspend'] != null
          ? (r['is_suspend'] as int) == 1
          : rawStatus.contains('SUSPEND');

      return ResellerSummary(
        kode: kode,
        isAktif: isAktif,
        isSuspend: isSuspend,
        kodeUpline: r['kode_upline'].toString(),
        nama: r['nama'].toString(),
        limitSaldo: (r['limit_saldo'] as int?) ?? 0,
        saldo: (r['saldo'] as int?) ?? 0,
        namaPemilik: r['nama_pemilik'].toString(),
        keterangan: r['keterangan'].toString(),
        tglAktivitas: r['tgl_aktivitas'].toString(),
        lastValidDepositDate: lastDepRaw,
        daysSinceLastDeposit: diffDays,
        phones: phoneMap[kode] ?? [],
        latestNote: latestNoteMap[kode],
        isInRekap: rekapSet.contains(kode.toUpperCase()),
      );
    }).toList();
  }

  Future<List<DepositRecord>> getDepositHistoryForRs(String kodeRs) async {
    final db = await instance.database;
    final maps = await db.query(
      'deposit_history',
      where: 'kode_rs = ?',
      whereArgs: [kodeRs.toUpperCase()],
      orderBy: 'tanggal_iso DESC, id DESC',
    );
    return maps
        .map((m) => DepositRecord(
              id: m['id'] as int?,
              kodeRs: m['kode_rs'].toString(),
              namaRs: m['nama_rs'].toString(),
              tanggalRaw: m['tanggal_raw'].toString(),
              tanggalIso: m['tanggal_iso'].toString(),
              nominal: (m['nominal'] as int?) ?? 0,
              saldoAkhir: (m['saldo_akhir'] as int?) ?? 0,
              keterangan: m['keterangan'].toString(),
              isValid: (m['is_valid'] as int?) == 1,
            ))
        .toList();
  }

  Future<List<DepositRecord>> getAllDepositRecords() async {
    final db = await instance.database;
    final maps = await db.rawQuery('''
      SELECT d.*,
             CASE WHEN TRIM(d.nama_rs) != '' THEN d.nama_rs ELSE COALESCE(r.nama, '') END AS resolved_nama
      FROM deposit_history d
      LEFT JOIN resellers r ON d.kode_rs = r.kode
      ORDER BY d.tanggal_iso DESC, d.id DESC
    ''');
    return maps
        .map((m) => DepositRecord(
              id: m['id'] as int?,
              kodeRs: m['kode_rs'].toString(),
              namaRs: m['resolved_nama'].toString(),
              tanggalRaw: m['tanggal_raw'].toString(),
              tanggalIso: m['tanggal_iso'].toString(),
              nominal: (m['nominal'] as int?) ?? 0,
              saldoAkhir: (m['saldo_akhir'] as int?) ?? 0,
              keterangan: m['keterangan'].toString(),
              isValid: (m['is_valid'] as int?) == 1,
            ))
        .toList();
  }

  Future<List<PhoneRecord>> getAllPhoneRecords() async {
    final db = await instance.database;
    final maps = await db.rawQuery('''
      SELECT p.*,
             CASE WHEN TRIM(p.nama_rs) != '' THEN p.nama_rs ELSE COALESCE(r.nama, '') END AS resolved_nama
      FROM reseller_phones p
      LEFT JOIN resellers r ON p.kode_rs = r.kode
      ORDER BY p.kode_rs ASC, p.id ASC
    ''');
    return maps
        .map((m) => PhoneRecord(
              id: m['id'] as int?,
              kodeRs: m['kode_rs'].toString(),
              namaRs: m['resolved_nama'].toString(),
              phoneNumber: m['phone_number'].toString(),
              label: m['label'].toString(),
            ))
        .toList();
  }
}

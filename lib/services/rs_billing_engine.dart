import 'dart:convert';
import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class ResellerSummary {
  final String kode;
  final String status;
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

  ResellerSummary({
    required this.kode,
    required this.status,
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
  });

  /// Tagihan adalah saldo minus yang terpakai saat ini
  int get tagihan => saldo < 0 ? saldo.abs() : 0;

  /// Jatuh tempo jika memiliki tagihan (>0) dan deposit valid terakhir >= 7 hari
  bool get isOverdue7Days =>
      tagihan > 0 && (daysSinceLastDeposit != null && daysSinceLastDeposit! >= 7);
}

class DepositRecord {
  final int? id;
  final String kodeRs;
  final String tanggalRaw;
  final String tanggalIso;
  final int nominal;
  final String keterangan;
  final bool isValid;

  DepositRecord({
    this.id,
    required this.kodeRs,
    required this.tanggalRaw,
    required this.tanggalIso,
    required this.nominal,
    required this.keterangan,
    required this.isValid,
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
    final path = join(dbPath, 'otomax_billing_v2.db');
    _database = await openDatabase(path, version: 1, onCreate: _createDB);
    return _database!;
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE resellers (
        kode TEXT PRIMARY KEY,
        status TEXT NOT NULL,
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
      CREATE TABLE deposit_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        tanggal_raw TEXT NOT NULL,
        tanggal_iso TEXT NOT NULL,
        nominal INTEGER NOT NULL,
        keterangan TEXT NOT NULL,
        is_valid INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE reseller_phones (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        phone_number TEXT NOT NULL,
        label TEXT NOT NULL,
        UNIQUE(kode_rs, phone_number)
      )
    ''');
  }

  // ==========================================================================
  // UNIVERSAL PARSER SPREADSHEET (.XLSX, .XLS HTML/TEKS OTOMAX, .CSV)
  // ==========================================================================
  static String _extractTextSpan(dynamic span) {
    if (span == null) return '';
    try {
      final text = span.text?.toString() ?? '';
      final children = span.children as List?;
      if (children == null || children.isEmpty) return text;
      return text + children.map(_extractTextSpan).join();
    } catch (_) {
      return span.toString();
    }
  }

  static String cellToString(Data? cell) {
    final val = cell?.value;
    if (val == null) return '';
    switch (val) {
      case TextCellValue():
        return _extractTextSpan(val.value).trim();
      case IntCellValue():
        return val.value.toString();
      case DoubleCellValue():
        if (val.value == val.value.roundToDouble()) {
          return val.value.round().toString();
        }
        return val.value.toString();
      case BoolCellValue():
        return val.value.toString();
      case DateCellValue():
        final d = val.day.toString().padLeft(2, '0');
        final m = val.month.toString().padLeft(2, '0');
        return '$d/$m/${val.year}';
      case DateTimeCellValue():
        final d = val.day.toString().padLeft(2, '0');
        final m = val.month.toString().padLeft(2, '0');
        final h = val.hour.toString().padLeft(2, '0');
        final min = val.minute.toString().padLeft(2, '0');
        return '$d/$m/${val.year} $h.$min';
      case TimeCellValue():
        final h = val.hour.toString().padLeft(2, '0');
        final min = val.minute.toString().padLeft(2, '0');
        return '$h:$min';
      case FormulaCellValue():
        return val.formula.trim();
    }
  }

  /// Mengubah berbagai format spreadsheet (.xlsx, .xls HTML/TSV, .csv) menjadi Map<NamaSheet, Baris>
  static Map<String, List<List<String>>> parseSpreadsheetBytes(
    Uint8List bytes,
    String fileName,
  ) {
    if (bytes.isEmpty) {
      throw Exception('File kosong (0 byte).');
    }

    // 1. Cek signature ZIP (PK\x03\x04) -> Format standar .XLSX
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      final workbook = Excel.decodeBytes(bytes);
      final Map<String, List<List<String>>> result = {};
      for (final entry in workbook.tables.entries) {
        final rows = entry.value.rows
            .map((r) => r.map((c) => cellToString(c)).toList())
            .where((r) => r.any((cell) => cell.isNotEmpty))
            .toList();
        if (rows.isNotEmpty) {
          result[entry.key] = rows;
        }
      }
      return result;
    }

    // 2. Cek signature OLE2 (D0 CF 11 E0) -> Excel biner lama 97-2003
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

    // 3. Dekode sebagai teks (ekspor .xls HTML table OtoMax, .csv, atau .tsv)
    String content = utf8.decode(bytes, allowMalformed: true);
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1); // hapus UTF-8 BOM
    }

    final lowerPreview = content.length > 2000
        ? content.substring(0, 2000).toLowerCase()
        : content.toLowerCase();

    // 3a. Format HTML Table (.xls ekspor standar OtoMax / DevExpress)
    if (lowerPreview.contains('<table') || lowerPreview.contains('<tr')) {
      final rows = _parseHtmlTableRows(content);
      if (rows.isEmpty) {
        throw Exception('Tabel HTML di dalam file "$fileName" kosong.');
      }
      return {'Sheet1': rows};
    }

    // 3b. Format CSV / TSV / Semicolon
    final rows = _parseDelimitedTextRows(content);
    if (rows.isEmpty) {
      throw Exception('Tidak ada baris data terbaca dari file "$fileName".');
    }
    return {'Sheet1': rows};
  }

  static List<List<String>> _parseHtmlTableRows(String html) {
    final List<List<String>> rows = [];
    final trRegex = RegExp(r'<tr[^>]*>(.*?)</tr>', caseSensitive: false, dotAll: true);
    final tdRegex = RegExp(r'<t[dh][^>]*>(.*?)</t[dh]>', caseSensitive: false, dotAll: true);
    final tagRegex = RegExp(r'<[^>]*>');

    for (final trMatch in trRegex.allMatches(html)) {
      final trContent = trMatch.group(1) ?? '';
      final List<String> cells = [];
      for (final tdMatch in tdRegex.allMatches(trContent)) {
        String cellText = (tdMatch.group(1) ?? '')
            .replaceAll(tagRegex, ' ')
            .replaceAll('&nbsp;', ' ')
            .replaceAll('&amp;', '&')
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        cells.add(cellText);
      }
      if (cells.isNotEmpty && cells.any((c) => c.isNotEmpty)) {
        rows.add(cells);
      }
    }
    return rows;
  }

  static List<List<String>> _parseDelimitedTextRows(String text) {
    final lines = text.split(RegExp(r'\r?\n')).where((l) => l.trim().isNotEmpty).toList();
    if (lines.isEmpty) return [];

    // Deteksi otomatis pemisah kolom dari baris header (Tab, Titik Koma, atau Koma)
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

    // Format desimal titik 1-2 digit di akhir (contoh: -50563375.0 atau 1500.50)
    if (RegExp(r'^-?\d+\.\d{1,2}$').hasMatch(str)) {
      return double.tryParse(str)?.round() ?? 0;
    }
    // Format desimal koma 1-2 digit di akhir (contoh: -50563375,00)
    if (RegExp(r'^-?\d+,\d{1,2}$').hasMatch(str)) {
      return double.tryParse(str.replaceAll(',', '.'))?.round() ?? 0;
    }

    // Hapus pemisah ribuan titik/koma (contoh: -50.563.375 -> -50563375)
    str = str.replaceAll('.', '').replaceAll(',', '');
    return int.tryParse(str) ?? 0;
  }

  static DateTime? parseOtomaxDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    // Jika angka serial tanggal Excel (contoh: 46352 atau 46352.85)
    final serialNum = double.tryParse(s);
    if (serialNum != null && serialNum > 30000 && serialNum < 80000) {
      return DateTime(1899, 12, 30).add(Duration(days: serialNum.floor()));
    }

    final isoTry = DateTime.tryParse(s);
    if (isoTry != null) return isoTry;

    final datePart = s.split(' ').first;
    final sep = datePart.contains('/') ? '/' : (datePart.contains('-') ? '-' : '');
    if (sep.isNotEmpty) {
      final parts = datePart.split(sep);
      if (parts.length == 3) {
        final p0 = int.tryParse(parts[0]);
        final p1 = int.tryParse(parts[1]);
        final p2 = int.tryParse(parts[2]);
        if (p0 != null && p1 != null && p2 != null) {
          // Format YYYY-MM-DD
          if (parts[0].length == 4) {
            return DateTime(p0, p1, p2);
          }
          // Format DD/MM/YYYY
          final fullYear = p2 < 100 ? 2000 + p2 : p2;
          return DateTime(fullYear, p1, p0);
        }
      }
    }
    return null;
  }

  static String normalizePhone(String raw) {
    String clean = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (clean.startsWith('62')) {
      clean = '0${clean.substring(2)}';
    } else if (clean.startsWith('+62')) {
      clean = '0${clean.substring(3)}';
    }
    return clean;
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

  // ==========================================================================
  // 1. IMPOR MASTER RS
  // ==========================================================================
  Future<String> importMasterRsRows(List<List<String>> rows, String sheetName) async {
    if (rows.length < 2) {
      throw Exception('Sheet "$sheetName" kosong atau hanya berisi judul kolom.');
    }

    final headers = rows.first.map((c) => c.toLowerCase().trim()).toList();

    int idxStatus = headers.indexWhere((h) => h.contains('status'));
    int idxUpline = headers.indexWhere((h) => h.contains('upline'));
    int idxKode = headers.indexWhere((h) => h == 'kode' || h == 'kode rs' || h == 'id');
    int idxNama = headers.indexWhere((h) => h == 'nama' || h == 'nama rs');
    int idxLimit = headers.indexWhere((h) => h.contains('limit'));
    int idxSaldo = headers.indexWhere((h) => h == 'saldo');
    int idxPemilik = headers.indexWhere((h) => h.contains('pemilik'));
    int idxKet = headers.indexWhere((h) => h.contains('keterangan'));
    int idxAktivitas = headers.indexWhere((h) => h.contains('aktivitas') || h.contains('tgl'));

    if (idxKode == -1) {
      if (idxStatus == 0) {
        idxUpline = 1;
        idxKode = 2;
        idxNama = 3;
        idxLimit = 4;
        idxSaldo = 5;
        idxPemilik = 6;
        idxKet = 7;
        idxAktivitas = 8;
      } else {
        idxUpline = 0;
        idxKode = 1;
        idxNama = 2;
        idxLimit = 3;
        idxSaldo = 4;
        idxPemilik = 5;
        idxKet = 6;
        idxAktivitas = 7;
      }
    }

    final db = await instance.database;
    int importedCount = 0;

    await db.transaction((txn) async {
      await txn.delete('resellers');
      for (int i = 1; i < rows.length; i++) {
        final row = rows[i];
        final kode = _cell(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final rawStatus = idxStatus >= 0 ? _cell(row, idxStatus).toUpperCase() : 'AKTIF';
        final statusClean = rawStatus.isEmpty ? 'AKTIF' : rawStatus;

        await txn.insert(
          'resellers',
          {
            'kode': kode,
            'status': statusClean,
            'kode_upline': _cell(row, idxUpline).toUpperCase(),
            'nama': _cell(row, idxNama),
            'limit_saldo': parseOtomaxNumber(_cell(row, idxLimit)),
            'saldo': parseOtomaxNumber(_cell(row, idxSaldo)),
            'nama_pemilik': _cell(row, idxPemilik),
            'keterangan': _cell(row, idxKet),
            'tgl_aktivitas': _cell(row, idxAktivitas),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedCount++;
      }
    });

    if (importedCount == 0) {
      throw Exception('0 baris terbaca dari "$sheetName". Pastikan kolom "Kode" tersedia.');
    }

    return 'Berhasil mengimpor $importedCount akun Master RS ($sheetName).';
  }

  // ==========================================================================
  // 2. IMPOR HISTORI DEPOSIT
  // ==========================================================================
  Future<String> importDepositRows(List<List<String>> rows, String sheetName) async {
    if (rows.length < 2) {
      throw Exception('Sheet "$sheetName" kosong.');
    }

    final headers = rows.first.map((c) => c.toLowerCase().trim()).toList();

    int idxKode = headers.indexWhere((h) => h.contains('kode') || h.contains('reseller') || h == 'id');
    int idxTgl = headers.indexWhere((h) => h.contains('tgl') || h.contains('tanggal') || h.contains('waktu'));
    int idxNominal = headers.indexWhere((h) => h.contains('jumlah') || h.contains('nominal') || h.contains('kredit') || h.contains('deposit'));
    int idxKet = headers.indexWhere((h) => h.contains('ket') || h.contains('catatan') || h.contains('berita'));

    if (idxKode == -1) idxKode = 1;
    if (idxTgl == -1) idxTgl = 0;
    if (idxNominal == -1) idxNominal = 2;
    if (idxKet == -1) idxKet = 3;

    final db = await instance.database;
    int totalRows = 0;
    int validRows = 0;

    await db.transaction((txn) async {
      await txn.delete('deposit_history');
      for (int i = 1; i < rows.length; i++) {
        final row = rows[i];
        final kode = _cell(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final rawDateStr = _cell(row, idxTgl);
        final parsedDt = parseOtomaxDate(rawDateStr);
        final isoStr = parsedDt != null ? parsedDt.toIso8601String() : '';

        final nominal = parseOtomaxNumber(_cell(row, idxNominal));
        final ket = _cell(row, idxKet);
        final valid = isDepositValid(nominal, ket);

        await txn.insert('deposit_history', {
          'kode_rs': kode,
          'tanggal_raw': rawDateStr,
          'tanggal_iso': isoStr,
          'nominal': nominal,
          'keterangan': ket,
          'is_valid': valid ? 1 : 0,
        });

        totalRows++;
        if (valid) validRows++;
      }
    });

    if (totalRows == 0) {
      throw Exception('0 mutasi deposit terbaca dari "$sheetName".');
    }

    return 'Berhasil mengimpor $totalRows mutasi deposit ($validRows deposit valid,${totalRows - validRows} ditarik/batal).';
  }

  // ==========================================================================
  // 3. IMPOR DATA PENGIRIM / NO. TELP RS
  // ==========================================================================
  Future<String> importPhoneRows(List<List<String>> rows, String sheetName) async {
    if (rows.length < 2) {
      throw Exception('Sheet "$sheetName" kosong.');
    }

    final headers = rows.first.map((c) => c.toLowerCase().trim()).toList();

    int idxKode = headers.indexWhere((h) => h.contains('kode') || h.contains('reseller') || h == 'id');
    int idxPhone = headers.indexWhere((h) => h.contains('pengirim') || h.contains('telp') || h.contains('hp') || h.contains('nomor') || h.contains('tujuan'));
    int idxLabel = headers.indexWhere((h) => h.contains('tipe') || h.contains('jenis') || h.contains('keterangan') || h.contains('nama'));

    if (idxKode == -1) idxKode = 0;
    if (idxPhone == -1) idxPhone = 1;

    final db = await instance.database;
    int count = 0;

    await db.transaction((txn) async {
      await txn.delete('reseller_phones');
      for (int i = 1; i < rows.length; i++) {
        final row = rows[i];
        final kode = _cell(row, idxKode).toUpperCase();
        final rawPhone = _cell(row, idxPhone);
        final phone = normalizePhone(rawPhone);
        if (kode.isEmpty || phone.length < 8) continue;

        final label = idxLabel >= 0 ? _cell(row, idxLabel) : 'Pengirim';
        await txn.insert(
          'reseller_phones',
          {
            'kode_rs': kode,
            'phone_number': phone,
            'label': label.isEmpty ? 'Pengirim' : label,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        count++;
      }
    });

    if (count == 0) {
      throw Exception('0 nomor telepon terbaca dari "$sheetName".');
    }

    return 'Berhasil mengimpor $count nomor pengirim/telepon RS.';
  }

  // ==========================================================================
  // STATISTIK & QUERY DATA GABUNGAN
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

      return ResellerSummary(
        kode: kode,
        status: r['status'].toString(),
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
              tanggalRaw: m['tanggal_raw'].toString(),
              tanggalIso: m['tanggal_iso'].toString(),
              nominal: (m['nominal'] as int?) ?? 0,
              keterangan: m['keterangan'].toString(),
              isValid: (m['is_valid'] as int?) == 1,
            ))
        .toList();
  }
}

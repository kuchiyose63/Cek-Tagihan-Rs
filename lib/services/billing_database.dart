import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../models/billing_models.dart';
import 'spreadsheet_parser.dart';

class BillingDbHelper {
  static final BillingDbHelper instance = BillingDbHelper._init();
  static Database? _database;

  BillingDbHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'tagihan_rs_complete_v2.db');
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
      CREATE TABLE IF NOT EXISTS resellers (
        kode TEXT PRIMARY KEY,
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
        is_suspend INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS deposits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        tanggal TEXT NOT NULL,
        tanggal_iso TEXT NOT NULL,
        jumlah INTEGER NOT NULL DEFAULT 0,
        keterangan TEXT NOT NULL,
        is_penarikan INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS senders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        tipe TEXT NOT NULL,
        nomor TEXT NOT NULL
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
  // 1. SIMPAN TABEL BELUM TUNTAS (DARI ONEDRIVE ATAU FILE BACKUP)
  // ==========================================================================
  Future<int> _saveBelumTuntasParsed(
    DatabaseExecutor db,
    ParsedBelumTuntasTable parsed,
  ) async {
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
        h != 'tipe pengirim' &&
        (h.contains('hp') ||
            h.contains('wa') ||
            h.contains('telp') ||
            h.contains('nomor') ||
            h.contains('pengirim') ||
            h.contains('kontak')));

    await setSetting('belum_tuntas_headers', jsonEncode(headers));
    await db.delete('belum_tuntas_items');
    final batch = db.batch();
    int count = 0;

    for (int i = 0; i < parsed.rows.length; i++) {
      final row = parsed.rows[i];
      String kode = _cell(row, idxKode).toUpperCase();
      String nama = _cell(row, idxNama);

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

      bool isSuspend = idxSuspend >= 0
          ? SpreadsheetParser.isTruthy(_cell(row, idxSuspend))
          : false;
      bool isAktif = idxAktif >= 0
          ? SpreadsheetParser.isTruthy(_cell(row, idxAktif))
          : true;
      if (ket.toUpperCase().contains('SUSPEND')) isSuspend = true;
      if (ket.toUpperCase().contains('NONAKTIF') ||
          ket.toUpperCase().contains('NON AKTIF')) {
        isAktif = false;
      }

      final rawTgl = _cell(row, idxAktivitas);
      final dtTgl = SpreadsheetParser.parseOtomaxDate(rawTgl);
      final displayTgl = SpreadsheetParser.formatDisplayDate(rawTgl, dtTgl);

      final limitSaldo = idxLimit >= 0
          ? SpreadsheetParser.parseOtomaxNumber(_cell(row, idxLimit))
          : 0;

      int saldo = 0;
      int tagihan = 0;
      if (idxSaldo >= 0) {
        saldo = SpreadsheetParser.parseOtomaxNumber(_cell(row, idxSaldo));
        tagihan = saldo < 0 ? saldo.abs() : 0;
      }
      if (idxTagihan >= 0) {
        final nom = SpreadsheetParser.parseOtomaxNumber(_cell(row, idxTagihan));
        if (nom != 0) {
          tagihan = nom.abs();
          if (idxSaldo == -1) saldo = -tagihan;
        }
      }

      if (idxSaldo == -1 && idxTagihan == -1) {
        for (final cell in row) {
          final numVal = SpreadsheetParser.parseOtomaxNumber(cell);
          if (numVal < 0) {
            saldo = numVal;
            tagihan = numVal.abs();
            break;
          }
        }
      }

      final List<String> phones = [];
      if (idxPhone >= 0) {
        final p = SpreadsheetParser.normalizePhone(_cell(row, idxPhone));
        if (p.startsWith('0') && p.length >= 8) {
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
      count++;
    }

    await batch.commit(noResult: true);
    return count;
  }

  Future<String> importBelumTuntasFromSheets(
    dynamic sheetsMap, {
    String sourceLabel = 'OneDrive',
  }) async {
    final parsed = SpreadsheetParser.extractBelumTuntasTable(sheetsMap);
    final db = await instance.database;
    int count = 0;
    await db.transaction((txn) async {
      count = await _saveBelumTuntasParsed(txn, parsed);
    });
    if (count == 0) {
      throw Exception(
        '0 baris data terbaca pada tabel "BELUM TUNTAS" di sheet "${parsed.sourceSheet}".',
      );
    }
    return 'Berhasil mengambil $count data dari tabel BELUM TUNTAS ($sourceLabel • Sheet: ${parsed.sourceSheet}).\n'
        'Kolom terbaca (${parsed.headers.length}): ${parsed.headers.join(", ")}';
  }

  // ==========================================================================
  // 2. IMPOR DATA SEKALIGUS (ALL RS, MUTASI DEPOSIT, PENGIRIM, + BELUM TUNTAS)
  // ==========================================================================
  Future<String> importAllDataSekaligus(
    dynamic sheetsMap, {
    String sourceLabel = 'Excel',
  }) async {
    final map = sheetsMap as Map<String, dynamic>;
    final db = await instance.database;
    int rsCount = 0;
    int depoCount = 0;
    int senderCount = 0;
    int btCount = 0;

    final parsedBt = SpreadsheetParser.tryExtractBelumTuntasTable(map);

    await db.transaction((txn) async {
      if (parsedBt != null) {
        btCount = await _saveBelumTuntasParsed(txn, parsedBt);
      }

      for (final entry in map.entries) {
        final sheetNameUpper = entry.key.toUpperCase().trim();
        final rows = entry.value as List<List<String>>;
        if (rows.length < 2) continue;

        int headerIdx = 0;
        for (int r = 0; r < rows.length && r < 15; r++) {
          final joined = rows[r].join(' ').toLowerCase();
          if (joined.contains('kode') ||
              joined.contains('pengirim') ||
              joined.contains('saldo') ||
              joined.contains('jumlah') ||
              joined.contains('nominal') ||
              joined.contains('nama')) {
            headerIdx = r;
            break;
          }
        }

        final headers = rows[headerIdx].map((h) => h.trim()).toList();
        final lower = headers.map((h) => h.toLowerCase()).toList();

        final hasPengirimCol = lower.any((h) =>
            h != 'tipe pengirim' &&
            (h == 'pengirim' ||
                h.contains('pengirim') ||
                h == 'nomor' ||
                h == 'no hp' ||
                h == 'hp'));
        final hasSaldoOrLimit = lower.any((h) =>
            h == 'saldo' ||
            h.contains('sisa saldo') ||
            h.contains('limit') ||
            h.contains('upline'));
        final hasJumlahOrNominal = lower.any((h) =>
            h.contains('jumlah') ||
            h.contains('nominal') ||
            h.contains('deposit') ||
            h.contains('kredit') ||
            h.contains('debet'));
        final hasTanggalCol = lower.any((h) =>
            h == 'tanggal' ||
            h == 'tgl' ||
            h.contains('waktu') ||
            h.contains('tgl depo'));

        // A. DETEKSI SHEET PENGIRIM
        final isSenderSheet = sheetNameUpper.contains('PENGIRIM') ||
            (hasPengirimCol && !hasSaldoOrLimit && !hasJumlahOrNominal);

        if (isSenderSheet) {
          int idxTipe = lower.indexWhere((h) =>
              h == 'tipe' ||
              h == 'jenis' ||
              h == 'tipe pengirim' ||
              h == 'jenis pengirim');
          int idxNomor = lower.indexWhere((h) =>
              h != 'tipe pengirim' &&
              h != 'jenis pengirim' &&
              (h.contains('pengirim') ||
                  h.contains('nomor') ||
                  h.contains('hp') ||
                  h.contains('wa') ||
                  h.contains('telp') ||
                  h.contains('kontak')));
          int idxKode = lower.indexWhere((h) =>
              h.contains('kode') ||
              h == 'id' ||
              h.contains('id rs') ||
              h.contains('reseller'));

          if (idxNomor == -1 && headers.length >= 3) {
            idxTipe = 0;
            idxNomor = 1;
            idxKode = 2;
          }

          if (idxNomor >= 0 && idxKode >= 0) {
            await txn.delete('senders');
            final batch = txn.batch();
            final seen = <String>{};

            for (final row in rows.skip(headerIdx + 1)) {
              final tipe =
                  idxTipe >= 0 ? _cell(row, idxTipe).toUpperCase() : 'HP';
              if (tipe == 'YM' || tipe == 'EMAIL' || tipe == 'IP') continue;

              final rawNum = _cell(row, idxNomor);
              if (rawNum.contains('@')) continue;

              final phone = SpreadsheetParser.normalizePhone(rawNum);
              final kode = _cell(row, idxKode).toUpperCase();

              if (kode.isEmpty ||
                  !phone.startsWith('0') ||
                  phone.length < 8 ||
                  phone.length > 15) {
                continue;
              }
              final key = '$kode|$phone';
              if (seen.contains(key)) continue;
              seen.add(key);

              batch.insert('senders', {
                'kode_rs': kode,
                'tipe': tipe.isEmpty ? 'HP' : tipe,
                'nomor': phone,
              });
              senderCount++;
            }
            await batch.commit(noResult: true);
            continue;
          }
        }

        // B. DETEKSI SHEET MUTASI DEPOSIT
        if ((sheetNameUpper.contains('MUTASI') ||
                sheetNameUpper.contains('DEPO') ||
                (hasJumlahOrNominal && hasTanggalCol)) &&
            !hasSaldoOrLimit) {
          int idxKode = lower.indexWhere((h) =>
              h.contains('kode') || h == 'id' || h.contains('id rs'));
          int idxTgl = lower.indexWhere((h) =>
              h.contains('tanggal') ||
              h.contains('tgl') ||
              h.contains('waktu'));
          int idxJumlah = lower.indexWhere((h) =>
              h.contains('jumlah') ||
              h.contains('nominal') ||
              h.contains('deposit') ||
              h.contains('kredit'));
          int idxKet = lower.indexWhere((h) =>
              h.contains('keterangan') || h == 'ket' || h.contains('catatan'));

          if (idxKode >= 0 && idxJumlah >= 0) {
            await txn.delete('deposits');
            final batch = txn.batch();

            for (final row in rows.skip(headerIdx + 1)) {
              final kode = _cell(row, idxKode).toUpperCase();
              if (kode.isEmpty || kode == 'TOTAL') continue;

              final rawTgl = _cell(row, idxTgl);
              final dt = SpreadsheetParser.parseOtomaxDate(rawTgl);
              final displayTgl =
                  SpreadsheetParser.formatDisplayDate(rawTgl, dt);
              final isoTgl = dt != null ? dt.toIso8601String() : '';

              final jumlah =
                  SpreadsheetParser.parseOtomaxNumber(_cell(row, idxJumlah));
              if (jumlah == 0) continue;

              final ket = _cell(row, idxKet);
              final ketUpper = ket.toUpperCase();
              final isPenarikan = jumlah < 0 ||
                  ketUpper.contains('TARIK') ||
                  ketUpper.contains('PENARIKAN') ||
                  ketUpper.contains('TRANSFER KE') ||
                  ketUpper.contains('BATAL') ||
                  ketUpper.contains('KOREKSI');

              batch.insert('deposits', {
                'kode_rs': kode,
                'tanggal': displayTgl,
                'tanggal_iso': isoTgl,
                'jumlah': jumlah,
                'keterangan': ket,
                'is_penarikan': isPenarikan ? 1 : 0,
              });
              depoCount++;
            }
            await batch.commit(noResult: true);
            continue;
          }
        }

        // C. DETEKSI SHEET ALL RS (DATA MASTER RESELLER)
        if (sheetNameUpper.contains('ALL RS') ||
            sheetNameUpper.contains('RESELLER') ||
            sheetNameUpper.contains('MASTER') ||
            hasSaldoOrLimit) {
          if (parsedBt != null &&
              parsedBt.sourceSheet == entry.key &&
              rows.first.join(' ').toUpperCase().contains('BELUM TUNTAS')) {
            continue;
          }

          int idxKode = lower.indexWhere((h) =>
              h == 'kode' ||
              h == 'id' ||
              h == 'kode rs' ||
              h == 'kode reseller' ||
              h == 'id rs');
          int idxNama = lower.indexWhere((h) =>
              h == 'nama' ||
              h == 'nama toko' ||
              h == 'nama reseller' ||
              h == 'nama rs' ||
              (h.contains('nama') &&
                  !h.contains('pemilik') &&
                  !h.contains('penjab')));
          int idxUpline = lower.indexWhere((h) => h.contains('upline'));
          int idxPemilik = lower.indexWhere((h) =>
              h.contains('pemilik') ||
              h.contains('penjab') ||
              h.contains('pic'));
          int idxJadwal = lower.indexWhere(
              (h) => h.contains('jadwal') || h.contains('kategori'));
          int idxKet =
              lower.indexWhere((h) => h.contains('keterangan') || h == 'ket');
          int idxAktif = lower.indexWhere((h) => h == 'aktif');
          int idxSuspend =
              lower.indexWhere((h) => h == 'sus' || h.contains('suspend'));
          int idxAktivitas = lower.indexWhere((h) =>
              h.contains('aktivitas') ||
              h.contains('aktif terakhir') ||
              h.contains('tgl'));
          int idxLimit = lower.indexWhere((h) => h.contains('limit'));
          int idxSaldo =
              lower.indexWhere((h) => h == 'saldo' || h.contains('sisa saldo'));

          if (idxKode >= 0 && (idxNama >= 0 || idxSaldo >= 0)) {
            await txn.delete('resellers');
            final batch = txn.batch();

            for (final row in rows.skip(headerIdx + 1)) {
              final kode = _cell(row, idxKode).toUpperCase();
              final nama = _cell(row, idxNama);
              if (kode.isEmpty || kode == 'TOTAL') continue;

              final upline = _cell(row, idxUpline).toUpperCase();
              final pemilik = _cell(row, idxPemilik);
              final jadwal = _cell(row, idxJadwal);
              final ket = _cell(row, idxKet);

              bool isAktif = idxAktif >= 0
                  ? SpreadsheetParser.isTruthy(_cell(row, idxAktif))
                  : true;
              bool isSuspend = idxSuspend >= 0
                  ? SpreadsheetParser.isTruthy(_cell(row, idxSuspend))
                  : false;
              if (ket.toUpperCase().contains('SUSPEND')) isSuspend = true;
              if (ket.toUpperCase().contains('NONAKTIF')) isAktif = false;

              final rawTgl = _cell(row, idxAktivitas);
              final dt = SpreadsheetParser.parseOtomaxDate(rawTgl);
              final displayTgl =
                  SpreadsheetParser.formatDisplayDate(rawTgl, dt);

              final limitSaldo = idxLimit >= 0
                  ? SpreadsheetParser.parseOtomaxNumber(_cell(row, idxLimit))
                  : 0;
              final saldo = idxSaldo >= 0
                  ? SpreadsheetParser.parseOtomaxNumber(_cell(row, idxSaldo))
                  : 0;
              final tagihan = saldo < 0 ? saldo.abs() : 0;

              batch.insert(
                'resellers',
                {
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
                },
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
              rsCount++;
            }
            await batch.commit(noResult: true);
          }
        }
      }
    });

    if (rsCount == 0 && depoCount == 0 && senderCount == 0 && btCount == 0) {
      throw Exception(
        'Tidak ditemukan format tabel All RS, Mutasi Deposit, Pengirim, maupun Belum Tuntas di dalam file "$sourceLabel".\n'
        'Sheet ditemukan: ${map.keys.join(", ")}',
      );
    }

    final parts = <String>[];
    if (rsCount > 0) parts.add('• Data All RS: $rsCount akun');
    if (depoCount > 0) parts.add('• Mutasi Deposit: $depoCount transaksi');
    if (senderCount > 0) parts.add('• No. Pengirim: $senderCount nomor');
    if (btCount > 0) parts.add('• Tabel Belum Tuntas: $btCount akun');

    return 'Impor dari "$sourceLabel" berhasil:\n${parts.join("\n")}';
  }

  // ==========================================================================
  // CATATAN FOLLOW-UP & REKAP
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

  // HANYA 20 MUTASI DEPOSIT MASUK TERAKHIR UNTUK RIWAYAT MUTASI DEPOSIT RS
  Future<List<DepositMutation>> getDepositsForRs(String kodeRs) async {
    final db = await instance.database;
    final rsRows = await db.query('resellers', columns: ['kode', 'nama']);
    final nameMap = {
      for (final r in rsRows)
        r['kode'].toString().toUpperCase(): r['nama'].toString()
    };

    final maps = await db.query(
      'deposits',
      where: 'kode_rs = ? AND is_penarikan = 0 AND jumlah > 0',
      whereArgs: [kodeRs.toUpperCase()],
      orderBy: 'tanggal_iso DESC, id ASC',
      limit: 20,
    );
    return maps.map((m) {
      final k = m['kode_rs'].toString().toUpperCase();
      return DepositMutation(
        id: m['id'] as int?,
        kodeRs: k,
        namaRs: nameMap[k] ?? '',
        tanggal: m['tanggal'].toString(),
        jumlah: (m['jumlah'] as int?) ?? 0,
        keterangan: m['keterangan'].toString(),
        isPenarikan: false,
      );
    }).toList();
  }

  // ==========================================================================
  // QUERY DATA LENGKAP UNTUK KE-4 TAB
  // ==========================================================================
  Future<dynamic> _getPhonesMap(Database db) async {
    final senderRows = await db.query('senders', orderBy: 'id ASC');
    final map = <String, List<String>>{};
    for (final s in senderRows) {
      final k = s['kode_rs'].toString().toUpperCase();
      final num = s['nomor'].toString();
      map.putIfAbsent(k, () => []);
      if (!map[k]!.contains(num)) {
        map[k]!.add(num);
      }
    }
    return map;
  }

  Future<dynamic> _getLatestNotesMap(Database db) async {
    final noteRows = await db.query('reseller_notes', orderBy: 'id DESC');
    final map = <String, FollowUpNote>{};
    for (final n in noteRows) {
      final k = n['kode_rs'].toString().toUpperCase();
      if (!map.containsKey(k)) {
        map[k] = FollowUpNote(
          id: n['id'] as int?,
          kodeRs: k,
          statusFollowup: n['status_followup'].toString(),
          janjiBayarDate: n['janji_bayar_date'].toString(),
          catatan: n['catatan'].toString(),
          createdAt: n['created_at'].toString(),
        );
      }
    }
    return map;
  }

  Future<Set<String>> _getRekapSet(Database db) async {
    final rekapRows = await db.query('rekap_items');
    return {
      for (final row in rekapRows) row['kode_rs'].toString().toUpperCase()
    };
  }

  Future<List<BelumTuntasItem>> getAllBelumTuntasItems() async {
    final db = await instance.database;
    final headers = await getSavedHeaders();
    final rows = await db.query('belum_tuntas_items', orderBy: 'id ASC');
    final phonesMap =
        (await _getPhonesMap(db)) as Map<String, List<String>>;
    final latestNoteMap =
        (await _getLatestNotesMap(db)) as Map<String, FollowUpNote>;
    final rekapSet = await _getRekapSet(db);

    return rows.map((r) {
      final kode = r['kode'].toString().toUpperCase();
      List<String> phones = [];
      try {
        phones = (jsonDecode(r['phones_json'].toString()) as List<dynamic>)
            .map((e) => e.toString())
            .toList();
      } catch (_) {}
      if (phonesMap.containsKey(kode)) {
        for (final p in phonesMap[kode]!) {
          if (!phones.contains(p)) phones.add(p);
        }
      }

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

  Future<List<ResellerMaster>> getAllResellers() async {
    final db = await instance.database;
    final rows = await db.query('resellers', orderBy: 'tagihan DESC, kode ASC');
    final depoRows = await db.query(
      'deposits',
      where: 'is_penarikan = 0 AND jumlah > 0',
      orderBy: 'id ASC',
    );
    final phonesMap =
        (await _getPhonesMap(db)) as Map<String, List<String>>;
    final latestNoteMap =
        (await _getLatestNotesMap(db)) as Map<String, FollowUpNote>;
    final rekapSet = await _getRekapSet(db);

    final Map<String, dynamic> lastDepoMap = {};
    for (final d in depoRows) {
      final k = d['kode_rs'].toString().toUpperCase();
      final iso = d['tanggal_iso'].toString();
      final dt = iso.isNotEmpty ? DateTime.tryParse(iso) : null;
      final existing = lastDepoMap[k] as Map<String, dynamic>?;
      if (existing == null) {
        lastDepoMap[k] = <String, dynamic>{
          'tanggal': d['tanggal'].toString(),
          'jumlah': (d['jumlah'] as int?) ?? 0,
          'dt': dt,
        };
      } else {
        final oldDt = existing['dt'] as DateTime?;
        if (dt != null && (oldDt == null || dt.isAfter(oldDt))) {
          lastDepoMap[k] = <String, dynamic>{
            'tanggal': d['tanggal'].toString(),
            'jumlah': (d['jumlah'] as int?) ?? 0,
            'dt': dt,
          };
        } else if (dt == null && oldDt == null) {
          lastDepoMap[k] = <String, dynamic>{
            'tanggal': d['tanggal'].toString(),
            'jumlah': (d['jumlah'] as int?) ?? 0,
            'dt': null,
          };
        }
      }
    }

    final now = DateTime.now();

    return rows.map((r) {
      final kode = r['kode'].toString().toUpperCase();
      final tagihan = (r['tagihan'] as int?) ?? 0;
      final depoInfo = lastDepoMap[kode] as Map<String, dynamic>?;
      String lastDepoDate = '-';
      int lastDepoAmount = 0;
      int daysSince = -1;

      if (depoInfo != null) {
        lastDepoDate = depoInfo['tanggal'].toString();
        lastDepoAmount = (depoInfo['jumlah'] as int?) ?? 0;
        final dt = depoInfo['dt'] as DateTime?;
        if (dt != null) {
          daysSince = now.difference(dt).inDays;
        }
      }

      final isOverdue = tagihan > 0 && (daysSince >= 7 || depoInfo == null);

      return ResellerMaster(
        kode: kode,
        nama: r['nama'].toString(),
        kodeUpline: r['kode_upline'].toString(),
        namaPemilik: r['nama_pemilik'].toString(),
        jadwal: r['jadwal'].toString(),
        keterangan: r['keterangan'].toString(),
        tglAktivitas: r['tgl_aktivitas'].toString(),
        limitSaldo: (r['limit_saldo'] as int?) ?? 0,
        saldo: (r['saldo'] as int?) ?? 0,
        tagihan: tagihan,
        isAktif: (r['is_aktif'] as int?) == 1,
        isSuspend: (r['is_suspend'] as int?) == 1,
        phones: phonesMap[kode] ?? const [],
        lastDepositDate: lastDepoDate,
        lastDepositAmount: lastDepoAmount,
        daysSinceLastDeposit: daysSince,
        isOverdue7Days: isOverdue,
        latestNote: latestNoteMap[kode],
        isInRekap: rekapSet.contains(kode),
      );
    }).toList();
  }

  Future<List<DepositMutation>> getAllDeposits() async {
    final db = await instance.database;
    final rsRows = await db.query('resellers', columns: ['kode', 'nama']);
    final nameMap = {
      for (final r in rsRows)
        r['kode'].toString().toUpperCase(): r['nama'].toString()
    };

    final maps = await db.query('deposits', orderBy: 'id DESC');
    return maps.map((m) {
      final k = m['kode_rs'].toString().toUpperCase();
      return DepositMutation(
        id: m['id'] as int?,
        kodeRs: k,
        namaRs: nameMap[k] ?? '',
        tanggal: m['tanggal'].toString(),
        jumlah: (m['jumlah'] as int?) ?? 0,
        keterangan: m['keterangan'].toString(),
        isPenarikan: (m['is_penarikan'] as int?) == 1,
      );
    }).toList();
  }

  Future<List<SenderPhoneItem>> getAllSenders() async {
    final db = await instance.database;
    final rsRows =
        await db.query('resellers', columns: ['kode', 'nama', 'tagihan']);
    final btRows = await db
        .query('belum_tuntas_items', columns: ['kode', 'nama', 'tagihan']);

    final nameMap = <String, String>{};
    final tagihanMap = <String, int>{};

    for (final r in rsRows) {
      final k = r['kode'].toString().toUpperCase();
      nameMap[k] = r['nama'].toString();
      tagihanMap[k] = (r['tagihan'] as int?) ?? 0;
    }
    for (final b in btRows) {
      final k = b['kode'].toString().toUpperCase();
      nameMap.putIfAbsent(k, () => b['nama'].toString());
      if ((tagihanMap[k] ?? 0) == 0) {
        tagihanMap[k] = (b['tagihan'] as int?) ?? 0;
      }
    }

    final maps = await db.query('senders', orderBy: 'kode_rs ASC, id ASC');
    return maps.map((m) {
      final k = m['kode_rs'].toString().toUpperCase();
      return SenderPhoneItem(
        id: m['id'] as int?,
        kodeRs: k,
        namaRs: nameMap[k] ?? '',
        tipe: m['tipe'].toString(),
        nomor: m['nomor'].toString(),
        tagihanRs: tagihanMap[k] ?? 0,
      );
    }).toList();
  }

  Future<List<RekapReportItem>> getAllRekapReportItems() async {
    final btList = await getAllBelumTuntasItems();
    final rsList = await getAllResellers();

    final Map<String, RekapReportItem> combined = {};

    for (final bt in btList) {
      if (bt.isInRekap) {
        combined[bt.kode] = RekapReportItem(
          kode: bt.kode,
          nama: bt.nama,
          kodeUpline: bt.kodeUpline,
          namaPemilik: bt.namaPemilik,
          jadwal: bt.jadwal,
          keterangan: bt.keterangan,
          tglAktivitas: bt.tglAktivitas,
          tagihan: bt.tagihan,
          saldo: bt.saldo,
          isAktif: bt.isAktif,
          isSuspend: bt.isSuspend,
          phones: bt.phones,
          latestNote: bt.latestNote,
        );
      }
    }

    for (final rs in rsList) {
      if (rs.isInRekap && !combined.containsKey(rs.kode)) {
        combined[rs.kode] = RekapReportItem(
          kode: rs.kode,
          nama: rs.nama,
          kodeUpline: rs.kodeUpline,
          namaPemilik: rs.namaPemilik,
          jadwal: rs.jadwal,
          keterangan: rs.keterangan,
          tglAktivitas: rs.tglAktivitas,
          tagihan: rs.tagihan,
          saldo: rs.saldo,
          isAktif: rs.isAktif,
          isSuspend: rs.isSuspend,
          phones: rs.phones,
          latestNote: rs.latestNote,
          daysSinceLastDeposit: rs.daysSinceLastDeposit,
          isOverdue7Days: rs.isOverdue7Days,
        );
      }
    }

    return combined.values.toList();
  }
}

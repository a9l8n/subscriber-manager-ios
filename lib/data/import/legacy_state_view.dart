/// عرض موحّد لحالة قديمة واحدة: يستخرج مجموعات المشتركين والحركات والإعدادات
/// بنفس ترتيب التطبيق القديم، ويسجّل أي عنصر غير صالح بدل إهماله.
class LegacyTransactionItem {
  const LegacyTransactionItem({
    required this.collection,
    required this.source,
    required this.seq,
    required this.row,
  });

  final String collection;
  final String source; // local | portal
  final int seq;
  final Map<String, dynamic> row;
}

class LegacyInvalidItem {
  const LegacyInvalidItem(this.collection, this.index, this.value, this.reason);
  final String collection;
  final int index;
  final Object? value;
  final String reason;
}

class LegacyStateView {
  const LegacyStateView._({
    required this.customers,
    required this.transactions,
    required this.closedPeriods,
    required this.settings,
    required this.invalidItems,
    required this.unknownTopLevelKeys,
  });

  final List<Map<String, dynamic>> customers;
  final List<LegacyTransactionItem> transactions;
  final List<Map<String, dynamic>> closedPeriods;
  final Map<String, dynamic> settings;
  final List<LegacyInvalidItem> invalidItems;
  final List<String> unknownTopLevelKeys;

  static const List<String> transactionCollections = [
    'transactions',
    'expenses',
    'expenseRecords',
    'expense_records',
    'salaryDeductions',
    'salary_deductions',
    'balancePurchases',
    'balance_purchases',
    'operations',
  ];

  static const Set<String> _topLevelKnown = {
    'version',
    'customers',
    'subscribers',
    'clients',
    'transactions',
    'expenses',
    'expenseRecords',
    'expense_records',
    'salaryDeductions',
    'salary_deductions',
    'balancePurchases',
    'balance_purchases',
    'operations',
    'closedPeriods',
    'settings',
  };

  factory LegacyStateView.from(Map<String, dynamic> state) {
    final invalid = <LegacyInvalidItem>[];

    List<Map<String, dynamic>> readList(String key) {
      final value = state[key];
      if (value == null) return const [];
      if (value is! List) {
        invalid.add(LegacyInvalidItem(key, -1, value, 'ليس قائمة'));
        return const [];
      }
      final out = <Map<String, dynamic>>[];
      for (var i = 0; i < value.length; i++) {
        final item = value[i];
        if (item is Map) {
          out.add(Map<String, dynamic>.from(item));
        } else {
          invalid.add(LegacyInvalidItem(key, i, item, 'عنصر ليس كائناً'));
        }
      }
      return out;
    }

    // نفس أولوية التطبيق: أول قائمة موجودة من المفاتيح الثلاثة.
    var customers = const <Map<String, dynamic>>[];
    String? chosen;
    for (final key in const ['customers', 'subscribers', 'clients']) {
      if (state[key] is List) {
        customers = readList(key);
        chosen = key;
        break;
      }
    }
    for (final key in const ['customers', 'subscribers', 'clients']) {
      if (key == chosen || !state.containsKey(key)) continue;
      invalid.add(LegacyInvalidItem(
          key, -1, state[key], 'مجموعة مشتركين زائدة غير مستعملة (محفوظة للحجر)'));
    }

    final settings = state['settings'] is Map
        ? Map<String, dynamic>.from(state['settings'] as Map)
        : <String, dynamic>{};
    if (state['settings'] != null && state['settings'] is! Map) {
      invalid.add(
          LegacyInvalidItem('settings', -1, state['settings'], 'ليس كائناً'));
    }

    final transactions = <LegacyTransactionItem>[];
    var seq = 0;
    for (final collection in transactionCollections) {
      final rows = readList(collection);
      for (var i = 0; i < rows.length; i++) {
        transactions.add(LegacyTransactionItem(
          collection: collection,
          source: 'local',
          seq: seq++,
          row: rows[i],
        ));
      }
    }
    final settingsHistory = settings['ftthHistory'];
    final historyRows = <Map<String, dynamic>>[];
    if (settingsHistory is List) {
      for (var i = 0; i < settingsHistory.length; i++) {
        final item = settingsHistory[i];
        if (item is Map) {
          historyRows.add(Map<String, dynamic>.from(item));
        } else {
          invalid.add(LegacyInvalidItem(
              'settings.ftthHistory', i, item, 'عنصر ليس كائناً'));
        }
      }
    } else if (settingsHistory != null) {
      invalid.add(LegacyInvalidItem(
          'settings.ftthHistory', -1, settingsHistory, 'ليس قائمة'));
    }
    for (final row in historyRows) {
      transactions.add(LegacyTransactionItem(
        collection: 'ftthHistory',
        source: 'portal',
        seq: seq++,
        row: row,
      ));
    }

    final closedPeriods = readList('closedPeriods');
    final unknownTop = [
      for (final key in state.keys)
        if (!_topLevelKnown.contains(key)) key
    ];

    return LegacyStateView._(
      customers: customers,
      transactions: transactions,
      closedPeriods: closedPeriods,
      settings: settings,
      invalidItems: invalid,
      unknownTopLevelKeys: unknownTop,
    );
  }
}

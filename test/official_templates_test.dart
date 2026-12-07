// القوالب الرسمية + المتغيرات المالية + طرق الدفع (MILANO Smart Experience).
// المثال الإلزامي: اشتراك 35,000، دين سابق 10,000 → تجديد بالدين: واصل 0، متبقي 45,000؛
// ثم تسديد 20,000: مستلم 20,000، متبقي 25,000. يدوي وتلقائي بنفس الأرقام.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/message_templates.dart';
import 'package:wakeel_app/services/messaging/gateway_models.dart';
import 'package:wakeel_app/services/messaging/milano_catalog.dart';
import 'package:wakeel_app/services/messaging/official_templates.dart';
import 'package:wakeel_app/services/messaging/payment_methods.dart';
import 'package:wakeel_app/services/messaging/rules_engine.dart';
import 'package:wakeel_app/services/messaging/template_engine.dart';

void _settings([Map<String, dynamic> s = const {}]) {
  AppState.i.localState = {
    'customers': [],
    'transactions': [],
    'closedPeriods': [],
    'settings': <String, dynamic>{...s},
  };
}

String _manual(String key,
        {double debt = 0,
        double? total,
        double amount = 0,
        double sub = 35000,
        double? paid,
        bool unpaid = false,
        double? prev,
        double? added,
        String? event}) =>
    MessageTemplates.render(key,
        name: 'علي حسين',
        startDate: '2026/12/01',
        endDate: '2027/01/01',
        remaining: '30 يوم',
        days: 30,
        debt: debt,
        totalDebt: total,
        amount: amount,
        subscriptionAmount: sub,
        paidAmount: paid,
        unpaid: unpaid,
        previousDebt: prev,
        addedDebt: added,
        eventType: event);

final _unreplaced = RegExp(r'\{[A-Za-z]+\}');

SubscriberFacts _fact({double debt = 0, double price = 35000}) => SubscriberFacts(
      id: 'p1',
      revision: 1,
      sourceUpdatedAt: DateTime.utc(2026, 12, 3, 7),
      portalDataAsOf: DateTime.utc(2026, 12, 3, 7),
      name: 'علي حسين',
      phone: '9647700000001',
      startAt: DateTime.utc(2026, 12, 1),
      expiresAt: DateTime.utc(2027, 1, 1),
      price: price,
      currentDebt: debt,
      identityConfirmed: true,
      consent: const Consent(status: 'granted', types: consentableEventTypes),
    );

void main() {
  setUp(() => _settings());

  group('المثال المالي الإلزامي (يدوي)', () {
    test('تجديد بالدين: مبلغ الاشتراك 35,000، الواصل 0، المتبقي 45,000 + طرق الدفع', () {
      final t = _manual(MessageTemplates.subscriptionRenewal,
          debt: 45000, total: 45000, amount: 35000, paid: 0, unpaid: true, prev: 10000, added: 35000,
          event: 'renewal');
      expect(t, startsWith('تحية طيبة 🌹'));
      expect(t, contains('عزيزي المشترك علي حسين'));
      expect(t, contains('▪️ مبلغ الاشتراك: 35,000 د.ع'));
      expect(t, contains('▪️ المبلغ الواصل: 0 د.ع'));
      expect(t, contains('▪️ المبلغ المتبقي بذمتكم: 45,000 د.ع'));
      expect(t, contains('طرق الدفع المتاحة'));
      expect(_unreplaced.hasMatch(t), isFalse, reason: t);
    });

    test('تسديد 20,000 لاحقاً: المستلم 20,000، المتبقي 25,000 + طرق الدفع (جزئي)', () {
      final t = _manual(MessageTemplates.debtPayment,
          debt: 25000, amount: 20000, paid: 20000, event: 'debtPayment');
      expect(t, contains('▪️ المبلغ المستلم: 20,000 د.ع'));
      expect(t, contains('▪️ المبلغ المتبقي بذمتكم: 25,000 د.ع'));
      expect(t, contains('طرق الدفع المتاحة'));
    });

    test('تسديد كامل: المتبقي 0 يظهر، وطرق الدفع ما تظهر', () {
      final t = _manual(MessageTemplates.debtPayment, debt: 0, amount: 25000, paid: 25000);
      expect(t, contains('▪️ المبلغ المستلم: 25,000 د.ع'));
      expect(t, contains('▪️ المبلغ المتبقي بذمتكم: 0 د.ع'));
      expect(t, isNot(contains('طرق الدفع')));
    });

    test('تجديد واصل بلا دين: الواصل 35,000 والمتبقي 0، بلا طرق دفع', () {
      final t = _manual(MessageTemplates.subscriptionRenewal,
          debt: 0, total: 0, amount: 35000, paid: 35000, event: 'renewal');
      expect(t, contains('▪️ المبلغ الواصل: 35,000 د.ع'));
      expect(t, contains('▪️ المبلغ المتبقي بذمتكم: 0 د.ع'));
      expect(t, isNot(contains('طرق الدفع')));
    });

    test('تجديد واصل مع دين سابق 10,000: الواصل 35,000 والمتبقي 10,000 + طرق الدفع', () {
      final t = _manual(MessageTemplates.subscriptionRenewal,
          debt: 10000, total: 10000, amount: 35000, paid: 35000, prev: 10000, event: 'renewal');
      expect(t, contains('▪️ المبلغ الواصل: 35,000 د.ع'));
      expect(t, contains('▪️ المبلغ المتبقي بذمتكم: 10,000 د.ع'));
      expect(t, contains('طرق الدفع المتاحة'));
    });

    test('تمديد مجاني: الواصل 0 وبلا سعر اشتراك بالرسالة', () {
      final t = _manual(MessageTemplates.subscriptionExtension,
          debt: 0, total: 0, amount: 0, sub: 0, paid: 0, event: 'extension');
      expect(t, contains('تم تمديد اشتراكك'));
      expect(t, contains('▪️ المبلغ الواصل: 0 د.ع'));
      expect(t, isNot(contains('مبلغ الاشتراك')));
    });

    test('{unpaid} ليس المبلغ الواصل، وسعر الاشتراك لا يُعتبر مستلماً بالدين', () {
      final t = MessageTemplates.render(MessageTemplates.subscriptionRenewal,
          text: 'واصل {paidAmount} | غير واصل {unpaid} | سعر {subscriptionAmount}',
          name: 'ع', startDate: '', endDate: '', remaining: '', debt: 35000,
          amount: 35000, subscriptionAmount: 35000, unpaid: true, paidAmount: 0);
      expect(t, 'واصل 0 | غير واصل 35,000 | سعر 35,000');
    });

    test('المبلغ الواصل غير معروف: سطره ينخفي (لا صفر وهمي ولا متغير ظاهر)', () {
      final t = _manual(MessageTemplates.subscriptionRenewal, debt: 5000, amount: 35000);
      expect(t, isNot(contains('المبلغ الواصل')));
      expect(_unreplaced.hasMatch(t), isFalse);
    });

    test('إضافة دين مستقل: المضاف والإجمالي + طرق الدفع', () {
      final t = _manual(MessageTemplates.debtAdded, debt: 25000, amount: 15000);
      expect(t, contains('▪️ المبلغ المضاف: 15,000 د.ع'));
      expect(t, contains('▪️ إجمالي المبلغ المستحق: 25,000 د.ع'));
      expect(t, contains('طرق الدفع المتاحة'));
    });

    test('كل القوالب اليدوية بلا متغيرات غير مستبدلة', () {
      for (final k in MessageTemplates.all) {
        final t = _manual(k.$1, debt: 5000, amount: 5000, paid: 5000);
        expect(_unreplaced.hasMatch(t), isFalse, reason: '${k.$1}: $t');
        expect(t, isNotEmpty);
      }
    });

    test('جرس التذكير لمشترك منتهي يستعمل رسالة الانتهاء', () {
      final t = MessageTemplates.render(MessageTemplates.expiryReminder,
          name: 'ع', startDate: '', endDate: '2026/11/30', remaining: 'منتهي', days: -2);
      expect(t, contains('بانتهاء اشتراككم'));
    });
  });

  group('طرق الدفع', () {
    String block(Map<String, dynamic> st) {
      _settings(st);
      return _manual(MessageTemplates.debtReminder, debt: 15000);
    }

    test('بلا أرقام: النقدي فقط مع أسواق قاسم وأوقات الدوام، ولا أرقام وهمية', () {
      final t = block({});
      expect(t, contains('• التسديد مباشرةً في المكتب.'));
      expect(t, isNot(contains('ماستر كارد')));
      expect(t, isNot(contains('زين كاش')));
      expect(t, contains('أسواق قاسم'));
      expect(t, contains('🕐 أوقات الدوام: من الواحدة ظهراً إلى السابعة مساءً'));
    });

    test('ماستر كارد وحده / زين كاش وحده / الكل', () {
      var t = block({PaymentMethods.mcNumber: '7101 2222', PaymentMethods.cashOn: false,
          PaymentMethods.zcOn: false});
      expect(t, contains('• ماستر كارد: 7101 2222'));
      expect(t, isNot(contains('زين كاش')));
      expect(t, isNot(contains('في المكتب.')));
      t = block({PaymentMethods.zcNumber: '07801234567', PaymentMethods.zcName: 'علي',
          PaymentMethods.cashOn: false});
      expect(t, contains('• زين كاش: 07801234567 (علي)'));
      expect(t, isNot(contains('ماستر')));
      t = block({PaymentMethods.mcNumber: 'MC-1', PaymentMethods.zcNumber: 'ZC-1'});
      expect(t, contains('• ماستر كارد: MC-1'));
      expect(t, contains('• زين كاش: ZC-1'));
      expect(t, contains('• التسديد مباشرةً في المكتب.'));
    });

    test('تعطيل طريقة يخفي سطرها حتى لو رقمها محفوظ، والتعديل ينعكس فوراً', () {
      var t = block({PaymentMethods.mcNumber: 'MC-1', PaymentMethods.mcOn: false});
      expect(t, isNot(contains('MC-1')));
      t = block({PaymentMethods.mcNumber: 'MC-2'});
      expect(t, contains('MC-2'));
    });

    test('كل الطرق معطلة: القسم كله يختفي', () {
      final t = block({PaymentMethods.mcOn: false, PaymentMethods.zcOn: false,
          PaymentMethods.cashOn: false});
      expect(t, isNot(contains('طرق الدفع')));
      expect(_unreplaced.hasMatch(t), isFalse);
    });

    test('ما تتكرر تعليمات المكتب: القالب اللي بيه {officeClosedInstructions} ما تنعاد بالقسم', () {
      _settings({});
      final t = MessageTemplates.render(MessageTemplates.debtReminder,
          text: '{officeClosedInstructions}\n{?{paymentMethods}?}',
          name: 'ع', startDate: '', endDate: '', remaining: '', debt: 1000);
      expect('أسواق قاسم'.allMatches(t).length, 1, reason: t);
    });

    test('ما تظهر برسائل الأعطال والعودة والإيقاف', () {
      for (final type in ['outage', 'restored', 'serviceSuspended', 'serviceResumed', 'broadcast']) {
        expect(PaymentMethods.needed(type, totalDebt: 50000), isFalse, reason: type);
      }
      expect(PaymentMethods.needed('expiry1d', totalDebt: 0), isTrue);
      expect(PaymentMethods.needed('debtPaid', totalDebt: 0), isFalse);
      expect(PaymentMethods.needed('debtPartial', totalDebt: 5000), isTrue);
    });
  });

  group('الحفاظ على القوالب المخصّصة والاعتماد والاستعادة', () {
    test('قالب تجديد مخصّص قديم يبقى للتمديد والتفعيل الخارجي لحد الاعتماد', () {
      _settings({'messageTemplates': {MessageTemplates.subscriptionRenewal: 'قالبي {name}'}});
      expect(MessageTemplates.textFor(MessageTemplates.subscriptionExtension), 'قالبي {name}');
      expect(MessageTemplates.textFor(MessageTemplates.externalActivation), 'قالبي {name}');
      expect(MessageTemplates.textFor(MessageTemplates.debtPayment),
          OfficialTemplates.debtPayment);
    });

    test('اعتماد الرسمية يحفظ نسخة، والاستعادة ترجّعها كما كانت', () {
      final st = <String, dynamic>{
        'messageTemplates': {MessageTemplates.debtPayment: 'قديم {amount}'}
      };
      final a = MessageTemplates.planAdopt(st, extra: {'milanoActive': {'renewal': 'v1'}});
      final st2 = {...st, 'messageTemplatesBackups': a.backups, 'messageTemplates': a.templates};
      expect(MessageTemplates.textFor(MessageTemplates.debtPayment, st2),
          OfficialTemplates.debtPayment);
      expect(MessageTemplates.backups(st2), hasLength(1));
      final r = MessageTemplates.planRestore(st2)!;
      expect(r.backup['milanoActive'], {'renewal': 'v1'});
      final st3 = {...st2, 'messageTemplates': r.templates, 'messageTemplatesBackups': r.rest};
      expect(MessageTemplates.textFor(MessageTemplates.debtPayment, st3), 'قديم {amount}');
      expect(MessageTemplates.backups(st3), isEmpty);
      expect(MessageTemplates.planRestore(st3), isNull);
    });

    test('النسخ الاحتياطية حدها 5 (الأحدث أولاً)', () {
      var st = <String, dynamic>{};
      for (var i = 0; i < 7; i++) {
        final a = MessageTemplates.planAdopt(
            {...st, 'messageTemplates': {MessageTemplates.debtPayment: 'ن$i'}});
        st = {...st, 'messageTemplatesBackups': a.backups, 'messageTemplates': a.templates};
      }
      final list = MessageTemplates.backups(st);
      expect(list, hasLength(5));
      expect((list.first['templates'] as Map)[MessageTemplates.debtPayment], 'ن6');
    });
  });

  group('الرسائل التلقائية (MILANO) بنفس المحرك والأرقام', () {
    Map<String, String> office() {
      _settings({});
      return MessageTemplates.officeValues();
    }

    test('تجديد بالدين: نفس أرقام اليدوي', () {
      final t = MilanoCatalog.render(OfficialTemplates.renewal, _fact(debt: 45000),
          days: 0, amount: 35000, office: office(), eventType: 'renewal',
          paidAmount: 0, subscriptionAmount: 35000, previousDebt: 10000, addedDebt: 35000,
          unpaid: true);
      expect(t, contains('▪️ مبلغ الاشتراك: 35,000 د.ع'));
      expect(t, contains('▪️ المبلغ الواصل: 0 د.ع'));
      expect(t, contains('▪️ المبلغ المتبقي بذمتكم: 45,000 د.ع'));
      expect(t, contains('طرق الدفع المتاحة'));
    });

    test('تسديد 20,000 (تلقائي): المستلم 20,000، المتبقي 25,000', () {
      final e = RulesEngine(
        rules: {
          'debtPartial': const RuleConfig(
              id: 'r', eventType: 'debtPartial', templateKey: 'debtPartial', enabled: true),
        },
        render: (k, f, {required days, amount = 0, remainingDebt = 0}) => '',
        renderOp: (k, f, x) => (
          text: MilanoCatalog.render(OfficialTemplates.debtPayment, f,
              days: 0, amount: x.amount, office: office(), eventType: x.eventType,
              paidAmount: x.paidAmount),
          missingData: false
        ),
        autoSend: true,
      );
      final r = e.onPayment(_fact(debt: 25000),
          opId: 'op1', amount: 20000, now: DateTime.utc(2026, 12, 3, 7));
      final text = r.confirm!.message.text;
      expect(text, contains('▪️ المبلغ المستلم: 20,000 د.ع'));
      expect(text, contains('▪️ المبلغ المتبقي بذمتكم: 25,000 د.ع'));
    });

    test('تجديد بلا أرقام مؤكدة: للمراجعة اليدوية فقط (لا إرسال تلقائي)', () {
      final e = RulesEngine(
        rules: {
          'renewal': const RuleConfig(
              id: 'r', eventType: 'renewal', templateKey: 'renewal', enabled: true,
              mode: RuleMode.auto),
        },
        render: (k, f, {required days, amount = 0, remainingDebt = 0}) => '',
        renderOp: (k, f, x) => (text: 'نص', missingData: x.paidAmount == null),
        autoSend: true,
      );
      final r = e.onRenewal(_fact(), opId: 'x', now: DateTime.utc(2026, 12, 3, 7));
      expect(r.confirm!.needsReview, isTrue);
      final r2 = e.onRenewal(_fact(), opId: 'y', now: DateTime.utc(2026, 12, 3, 7),
          figures: const OpFigures('renewal', paidAmount: 35000, subscriptionAmount: 35000));
      expect(r2.confirm!.needsReview, isFalse);
    });

    test('كل قوالب الكتالوج الرسمية بلا متغيرات غير مستبدلة', () {
      for (final k in MilanoCatalog.kinds) {
        final t = MilanoCatalog.render(k.defaultText, _fact(debt: 5000),
            days: 3, amount: 5000, office: office(), eventType: k.type, paidAmount: 5000);
        expect(_unreplaced.hasMatch(t), isFalse, reason: '${k.type}: $t');
        expect(TemplateEngine.check(k.defaultText).ok, isTrue, reason: k.type);
      }
    });
  });
}

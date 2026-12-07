// محرك القوالب v2: توافق تام مع شروط القوالب القديمة + الفقرات الاختيارية + كشف المتغيرات.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/message_templates.dart';
import 'package:wakeel_app/services/messaging/template_engine.dart';

// الشروط القديمة حرفياً (قبل v2)
String oldConditions(String t, {required bool hasDebt, required bool unpaid}) {
  String cond(String s, RegExp re, bool show) =>
      s.replaceAllMapped(re, (m) => show ? (m.group(1) ?? '') : '');
  t = cond(t, RegExp(r'\[\[(.*?)\]\]', dotAll: true), hasDebt);
  t = cond(t, RegExp(r'<<(.*?)>>', dotAll: true), unpaid);
  t = cond(t, RegExp(r'\(\((.*?)\)\)', dotAll: true), !unpaid && hasDebt);
  return t;
}

const legacyCustom = [
  'مرحبا {name}\n[[عليك دين {debt}]]\nشكراً',
  '[[ملاحظة بلا متغيرات]]\n{name}',
  '[[الاسم {name} والدين {totalDebt}]]',
  '<<دين التفعيل {addedDebt}>>((الباقي {totalDebt}))',
  'نص عادي بلا أي شرط {officeName}',
  '[[سطر1\nسطر2 {remainingDebt}]] و [[ثاني {amount}]]',
  // فقرات قديمة ببيانات المكتب فقط: تبقى بمعنى «عليه دين» كما كانت
  '[[📍 {officeLocation}]]\n[[{officeClosedInstructions}]]',
];

void main() {
  group('توافق القوالب القديمة', () {
    // القوالب الافتراضية السابقة + المخصّصة القديمة (بلا {? ?}): نفس الناتج القديم حرفياً
    final all = [...MessageTemplates.legacyDefaults.values, ...legacyCustom];
    for (final hasDebt in [false, true]) {
      for (final unpaid in [false, true]) {
        test('debt=$hasDebt unpaid=$unpaid: نفس الناتج القديم', () {
          for (final t in all) {
            expect(
                TemplateEngine.applyConditions(t,
                    hasDebt: hasDebt, unpaid: unpaid, values: const {}),
                oldConditions(t, hasDebt: hasDebt, unpaid: unpaid),
                reason: t);
          }
        });
      }
    }
  });

  group('الفقرات الاختيارية {? ?} (صيغة جديدة مستقلة)', () {
    test('تظهر فقط إذا كل متغيراتها متوفرة، بغض النظر عن الدين', () {
      const t = 'أهلاً\n{?ℹ️ {officeClosedInstructions}?}\n{?📍 {officeLocation}?}';
      final r = TemplateEngine.applyConditions(t,
          hasDebt: false,
          unpaid: false,
          values: {'officeClosedInstructions': 'سلّم المبلغ لأسواق قاسم', 'officeLocation': ''});
      expect(r, contains('{officeClosedInstructions}'));
      expect(r, isNot(contains('{officeLocation}')));
      expect(r, isNot(contains('{?')));
    });
    test('متغير غير متوفر بالقيم = مخفي', () {
      expect(
          TemplateEngine.applyConditions('{?x {officePhone}?}',
              hasDebt: true, unpaid: false, values: const {}),
          '');
    });
    test('[[..]] داخل نفس القالب يبقى بمعنى الدين', () {
      const t = '{?{officeName}?}[[دين]]';
      expect(
          TemplateEngine.applyConditions(t,
              hasDebt: false, unpaid: false, values: {'officeName': 'سما'}),
          '{officeName}');
    });
  });

  group('فحص القالب', () {
    test('متغير غير معروف وأقواس غير متوازنة', () {
      final c = TemplateEngine.check('أهلا {name} {nmae} [[ناقص {?مفتوح');
      expect(c.ok, isFalse);
      expect(c.unknownVars, ['nmae']);
      expect(c.issues, isNotEmpty);
    });
    test('كل القوالب الافتراضية سليمة', () {
      for (final e in MessageTemplates.defaults.entries) {
        expect(TemplateEngine.check(e.value).ok, isTrue, reason: e.key);
      }
      for (final e in MessageTemplates.legacyDefaults.entries) {
        expect(TemplateEngine.check(e.value).ok, isTrue, reason: 'legacy ${e.key}');
      }
    });
    test('كل متغير معروف له شرح عربي بالمحرر', () {
      for (final v in TemplateEngine.knownVars) {
        expect(TemplateEngine.varHelp[v], isNotNull, reason: v);
      }
    });
  });

  group('متغير تعليمات خارج الدوام', () {
    setUp(() {
      AppState.i.localState = {
        'customers': [],
        'transactions': [],
        'closedPeriods': [],
        'settings': <String, dynamic>{},
      };
    });
    test('الافتراضي هو النص المعتمد، والمحفوظ يتقدّم عليه', () {
      expect(MessageTemplates.applyOffice('{officeClosedInstructions}'),
          MessageTemplates.defaultOfficeClosedInstructions);
      (AppState.i.localState['settings'] as Map)['officeClosedInstructions'] = 'نص المستخدم';
      expect(MessageTemplates.applyOffice('{officeClosedInstructions}'), 'نص المستخدم');
    });
    test('قالب المستخدم المحفوظ لا يُستبدل', () {
      (AppState.i.localState['settings'] as Map)['messageTemplates'] = {
        MessageTemplates.debtReminder: 'قالبي الخاص {name}'
      };
      final r = MessageTemplates.render(MessageTemplates.debtReminder,
          name: 'علي', startDate: '', endDate: '', remaining: '', debt: 5000);
      expect(r, 'قالبي الخاص علي');
    });
  });
}

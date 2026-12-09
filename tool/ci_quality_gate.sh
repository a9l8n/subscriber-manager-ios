#!/usr/bin/env bash
# Automatic Quality Gate — يُشغَّل قبل أي بناء. أي فشل في المراحل الحرجة يوقف السكربت (exit != 0)
# فلا يصل البناء/النشر. لا نتجاوز الأخطاء ولا نعطّل اختبارات.
# التقارير تُحفظ في  $REPORT_DIR  (artifacts).
set -uo pipefail
REPORT_DIR="${REPORT_DIR:-${CM_BUILD_DIR:-$PWD}/quality_reports}"
mkdir -p "$REPORT_DIR"
SUMMARY="$REPORT_DIR/summary.txt"
: > "$SUMMARY"
FAIL=0

stage() { # stage <name> <critical:1|0> <cmd...>
  local name="$1" crit="$2"; shift 2
  echo "=== [$name] $* ==="
  "$@" > "$REPORT_DIR/$name.log" 2>&1
  local rc=$?
  tail -n 40 "$REPORT_DIR/$name.log"
  if [ $rc -ne 0 ]; then
    echo "--- [$name] errors/warnings (كامل) ---"
    grep -E "^ *(error|warning) •" "$REPORT_DIR/$name.log" | cut -c1-400 | head -120
  fi
  if [ $rc -ne 0 ]; then
    echo "--- [$name] تفاصيل فشل الاختبارات ---"
    grep -n -A18 "EXCEPTION CAUGHT\|^[0-9:]* *+[0-9]* *-[0-9]*: .*\[E\]" "$REPORT_DIR/$name.log" | cut -c1-260 | head -150
  fi
  if [ $rc -eq 0 ]; then
    echo "PASS  $name" | tee -a "$SUMMARY"
  elif [ "$crit" = "1" ]; then
    echo "FAIL  $name (critical, rc=$rc)" | tee -a "$SUMMARY"; FAIL=1
  else
    echo "WARN  $name (non-critical, rc=$rc)" | tee -a "$SUMMARY"
  fi
  return 0
}

stage pub_get 1 flutter pub get
if [ $FAIL -eq 0 ]; then
  # sqflite_common_ffi (مدخل ويندوز + اختبارات التكامل) تُضاف مؤقتاً وقت الفحص فقط ولا تُحفظ بـ pubspec المستودع،
  # كي يُحلَّل lib/main_windows.dart وtest/integration بالكامل دون إخفاء أي شيء.
  cp pubspec.yaml "$REPORT_DIR/pubspec.yaml.orig"; cp pubspec.lock "$REPORT_DIR/pubspec.lock.orig" 2>/dev/null || true
  stage gate_deps 1 flutter pub add --dev sqflite_common_ffi
fi
if [ $FAIL -eq 0 ]; then
  # يفشل على error و warning، ولا يفشل على info
  stage analyze 1 flutter analyze --no-fatal-infos
  # اختبارات وظيفية حرجة: منطق، عمليات مالية، محرك الفحص (منطق + خادم محلي بدون توقيت)
  stage tests_critical 1 flutter test --exclude-tags perf,integration --reporter expanded --file-reporter "json:$REPORT_DIR/tests_critical.json"
  # اختبارات التكامل (AppState + SQLite حقيقية + عمليات مالية). حرجة: فشلها يوقف البناء.
  # إعادة المحاولة فقط إذا فشل تنزيل مكتبة sqlite الجاهزة من GitHub (عطل شبكة عابر)، وليس عند فشل أي اختبار.
  if [ -d test/integration ]; then
    for attempt in 1 2 3; do
      "flutter" test --tags integration test/integration --reporter expanded --file-reporter "json:$REPORT_DIR/tests_integration.json" > "$REPORT_DIR/tests_integration.log" 2>&1
      rc=$?
      if [ $rc -ne 0 ] && grep -q "Building native assets failed" "$REPORT_DIR/tests_integration.log"; then
        echo "تنزيل sqlite فشل (محاولة $attempt/3) — إعادة المحاولة"; sleep 10; continue
      fi
      break
    done
    echo "=== [tests_integration] flutter test --tags integration test/integration ==="
    tail -n 40 "$REPORT_DIR/tests_integration.log"
    if [ $rc -ne 0 ]; then
      echo "--- [tests_integration] تفاصيل الفشل (كاملة) ---"
      grep -n -A22 "EXCEPTION CAUGHT\|^\s*\[E\]\|Test failed" "$REPORT_DIR/tests_integration.log" | cut -c1-300 | head -400
    fi
    if [ $rc -eq 0 ]; then echo "PASS  tests_integration" | tee -a "$SUMMARY"
    else echo "FAIL  tests_integration (critical, rc=$rc)" | tee -a "$SUMMARY"; FAIL=1; fi
  fi
  # قتل العملية أثناء الاسترداد (R08): حرج، ويُشغَّل وحده لأنه يطلق flutter test فرعياً.
  stage tests_recovery_kill 1 flutter test tool/recovery_kill_test.dart --reporter expanded --file-reporter "json:$REPORT_DIR/tests_recovery_kill.json"
  # اختبارات حساسة لسرعة البيئة: تُشغَّل وتُسجَّل، لكنها غير حرجة (لا توقف النشر بسبب مشغّل بطيء)
  # --concurrency=1: ملفات perf تُشغَّل واحداً بعد الآخر؛ بالتوازي يتقاسم المحرك والخادم التجريبي المعالج مع اختبارات أخرى فتتغير السرعة المقيسة.
  stage tests_perf 0 flutter test --tags perf --concurrency=1 --reporter expanded --file-reporter "json:$REPORT_DIR/tests_perf.json"
  cp "$REPORT_DIR/pubspec.yaml.orig" pubspec.yaml; cp "$REPORT_DIR/pubspec.lock.orig" pubspec.lock 2>/dev/null || true
  flutter pub get > /dev/null 2>&1 || true
fi

# إعادة طباعة تفاصيل فشل المراحل الحرجة بالنهاية (عرض فقط — لا يغيّر أي شرط):
# سجل الخطوة يُعرض من آخره، فتفاصيل مرحلة مبكرة كانت تختفي خلف مخرجات مراحل لاحقة.
if [ $FAIL -ne 0 ]; then
  for st in analyze tests_critical; do
    if grep -q "^FAIL  $st" "$SUMMARY" 2>/dev/null; then
      echo "---------- [$st] تفاصيل الفشل (مكررة بالنهاية) ----------"
      echo "-- أسماء الاختبارات الفاشلة --"
      grep -E "^[0-9:]+ \+[0-9]+ -[0-9]+: .*\[E\]$" "$REPORT_DIR/$st.log" | sed -E 's/^[0-9:]+ \+[0-9]+ -[0-9]+: //' | cut -c1-200 | sort -u | head -20
      grep -E "^ *(error|warning) •" "$REPORT_DIR/$st.log" | cut -c1-300 | head -15
      grep -n -A14 "EXCEPTION CAUGHT\|^[0-9:]* *+[0-9]* *-[0-9]*: .*\[E\]" "$REPORT_DIR/$st.log" | cut -c1-240 | head -40
    fi
  done
fi
echo "---------- Quality Gate summary ----------"
cat "$SUMMARY"
if [ $FAIL -ne 0 ]; then
  echo "QUALITY GATE: FAILED — البناء والنشر موقوفان."
  exit 1
fi
echo "QUALITY GATE: PASSED"

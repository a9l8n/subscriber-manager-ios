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
    grep -E "^ *(error|warning) •" "$REPORT_DIR/$name.log" | cut -c1-400 | head -80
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
  # يفشل على error و warning، ولا يفشل على info
  stage analyze 1 flutter analyze --no-fatal-infos
  # اختبارات وظيفية حرجة: منطق، عمليات مالية، محرك الفحص (منطق + خادم محلي بدون توقيت)
  stage tests_critical 1 flutter test --exclude-tags perf --reporter expanded --file-reporter "json:$REPORT_DIR/tests_critical.json"
  # اختبارات التكامل (AppState + SQLite حقيقية + عمليات مالية): sqflite_common_ffi تُضاف مؤقتاً داخل CI فقط
  # ولا تُحفظ بـ pubspec المستودع. حرجة: فشلها يوقف البناء.
  if [ -d test_integration ]; then
    cp pubspec.yaml "$REPORT_DIR/pubspec.yaml.orig"; cp pubspec.lock "$REPORT_DIR/pubspec.lock.orig" 2>/dev/null || true
    stage integration_deps 1 flutter pub add --dev sqflite_common_ffi
    if grep -q "FAIL  integration_deps" "$SUMMARY"; then :; else
      stage tests_integration 1 flutter test test_integration --reporter expanded --file-reporter "json:$REPORT_DIR/tests_integration.json"
    fi
    cp "$REPORT_DIR/pubspec.yaml.orig" pubspec.yaml; cp "$REPORT_DIR/pubspec.lock.orig" pubspec.lock 2>/dev/null || true
    flutter pub get > /dev/null 2>&1 || true
  fi
  # اختبارات حساسة لسرعة البيئة: تُشغَّل وتُسجَّل، لكنها غير حرجة (لا توقف النشر بسبب مشغّل بطيء)
  stage tests_perf 0 flutter test --tags perf --reporter expanded --file-reporter "json:$REPORT_DIR/tests_perf.json"
fi

echo "---------- Quality Gate summary ----------"
cat "$SUMMARY"
if [ $FAIL -ne 0 ]; then
  echo "QUALITY GATE: FAILED — البناء والنشر موقوفان."
  exit 1
fi
echo "QUALITY GATE: PASSED"

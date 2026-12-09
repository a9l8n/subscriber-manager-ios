#!/bin/bash
# قياس معزول Profile على المحاكي (GPU مضيف): جديد/قديم + ذاكرة/CPU + اختبار الفتح/الإغلاق
SP=C:/Users/MIALNO/AppData/Local/Temp/claude/s/806125792548/scratchpad
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
cd $SP/designwt
PKG=com.subscribermanager.app
runr() { # up to 3 attempts until a valid result line
  for a in 1 2 3; do
    run1 "$@"
    if grep -aqE 'BENCH_RESULT \{"screen|CHURN_RESULT' $SP/perf_$1.log; then break; fi
    cp $SP/perf_$1.log $SP/perf_$1.attempt$a.log
  done
}
run1() { # name dir target defines...
  name=$1; cd $SP/$2; tgt=$3; shift 3
  log=$SP/perf_$name.log
  : > $log
  flutter run -d emulator-5554 --profile -t $tgt "$@" > $log 2>&1 &
  pid=$!
  for i in $(seq 1 90); do
    if grep -aq "BENCH_RESULT\|CHURN_RESULT" $log; then break; fi
    sleep 5
  done
  sleep 3
  "$ADB" shell dumpsys meminfo $PKG 2>/dev/null | grep -E "TOTAL PSS|Java Heap|Native Heap|Graphics" > $SP/perf_${name}_mem.txt
  "$ADB" shell top -b -n 1 -H 2>/dev/null | grep -E "$PKG|PID" | head -8 > $SP/perf_${name}_cpu.txt
  "$ADB" shell am force-stop $PKG
  kill $pid 2>/dev/null
  sleep 3
}
runr new designwt tool/preview/device_demo.dart --dart-define=DEMO_BENCH=true --dart-define=DEMO_MODE=big
runr old oldwt tool/preview/device_demo.dart --dart-define=DEMO_BENCH=true --dart-define=DEMO_MODE=big
runr churn designwt tool/preview/device_demo.dart --dart-define=DEMO_CHURN=true --dart-define=DEMO_MODE=big
echo PERF_DONE > $SP/perf_done.txt

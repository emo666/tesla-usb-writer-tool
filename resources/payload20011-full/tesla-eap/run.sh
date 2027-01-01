#!/bin/sh
# run.sh — 老固件（2026.26.200.11，U 盘标签扇区方式）一键配置脚本：
#   1) libQtCarUtils / libQtCarGUI（召唤 1000m + 配置变化不自动重启）补丁，逐字节校验，不匹配跳过
#   2) 开 EAP：VAPI_autopilot=Enhanced + FEATURE_* + 5 秒保活
#   3) 没装 PlaidBox 就安装（车机需有网；没网跳过，下次再插 U 盘会重试）
# 说明：本脚本由 U 盘标签扇区里的启动命令在车机端执行；补丁字节按 2026.26.200.11 校验，不匹配会自动跳过。
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
L=/home/tesla/eap
LOG=$L/boot.log
mkdir -p "$L" /home/tesla/car-menu 2>/dev/null
log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }
odhex() { od -An -tx1 -j "$2" -N "$3" "$1" 2>/dev/null | tr -d ' \n'; }
mounted() { awk -v t="$1" '$2==t{f=1} END{exit !f}' /proc/mounts; }

i=0; while [ ! -w /home/tesla ] && [ $i -lt 60 ]; do sleep 2; i=$((i+1)); done
i=0; while [ $i -lt 90 ]; do sv status qtcar 2>/dev/null | grep -q '^run' && break; sleep 2; i=$((i+1)); done
log "boot start fw=$(cat /etc/customer-version 2>/dev/null) platform=$(cat /etc/product-platform 2>/dev/null)"

# ---- 1a) libQtCarUtils.so：配置变化不自动重启（call site -> mov eax,1）
#   原版构建 off=4706215 old=e8a474e3ff ｜ fsd-cn 构建 off=4675737 old=e842eee3ff
LB=/usr/tesla/UI/lib/libQtCarUtils.so.1.0.0
LC=/home/tesla/car-menu/libUtils.patch
if mounted "$LB"; then
  log "utils already mounted"
elif [ ! -f "$LB" ]; then
  log "utils missing"
else
  UM=""
  if [ "$(odhex "$LB" 4706215 5)" = "e8a474e3ff" ]; then
    UM=def; UOFF=4706215
  elif [ "$(odhex "$LB" 4675737 5)" = "e842eee3ff" ]; then
    UM=fsd; UOFF=4675737
  fi
  if [ -n "$UM" ]; then
    cp -f "$LB" "$LC"; chmod 644 "$LC"
    printf '\270\001\000\000\000' | dd of="$LC" bs=1 seek=$UOFF conv=notrunc 2>/dev/null
    if [ "$(odhex "$LC" $UOFF 5)" = "b801000000" ]; then
      echo 0 > /sys/kernel/security/xpin/enforce 2>/dev/null
      mount --bind "$LC" "$LB" && mount -o remount,bind,exec,nosuid,nodev "$LB"
      log "utils ok ($UM)"
    else
      log "utils verify fail"
    fi
  else
    log "utils skip (未知构建 $(wc -c < "$LB" 2>/dev/null))"
  fi
fi

# ---- 1b) libQtCarGUI.so：智能召唤 Travel/Proximity 限值 -> 1000.0f（2 处）
#   原版构建 off=47460321 / 47460353 ｜ fsd-cn 构建 off=44353809 / 44353840
GB=/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0
GC=/home/tesla/car-menu/libGUI.patch
if mounted "$GB"; then
  log "gui already mounted"
elif [ ! -f "$GB" ]; then
  log "gui missing"
else
  GM=""; G1=""; G2=""; N1=""; N2=""; GL=18
  if [ "$(odhex "$GB" 47460321 18)" = "c5f857c06685c90f85b2010000c5fa114318" ]; then
    GM=def; G1=47460321; G2=47460353; GL=18
    N1=c7431800007a449090909090909090909090
    N2=c7431c00007a449090909090909090909090
  elif [ "$(odhex "$GB" 44353809 27)" = "0f57c06685c90f859b0100006683fa10f30f1143180f867afbffff" ]; then
    GM=fsd; G1=44353809; G2=44353840; GL=27
    N1=c7431800007a446683fa10909090909090909090900f867afbffff
    N2=c7431c00007a446683fa16909090909090909090900f8662fbffff
  fi
  if [ -n "$GM" ]; then
    cp -f "$GB" "$GC"; chmod 644 "$GC"
    if [ "$GM" = def ]; then
      printf '\307\103\030\000\000\172\104\220\220\220\220\220\220\220\220\220\220\220' | dd of="$GC" bs=1 seek=47460321 conv=notrunc 2>/dev/null
      printf '\307\103\034\000\000\172\104\220\220\220\220\220\220\220\220\220\220\220' | dd of="$GC" bs=1 seek=47460353 conv=notrunc 2>/dev/null
    else
      printf '\307\103\030\000\000\172\104\146\203\372\020\220\220\220\220\220\220\220\220\220\220\017\206\172\373\377\377' | dd of="$GC" bs=1 seek=44353809 conv=notrunc 2>/dev/null
      printf '\307\103\034\000\000\172\104\146\203\372\026\220\220\220\220\220\220\220\220\220\220\017\206\142\373\377\377' | dd of="$GC" bs=1 seek=44353840 conv=notrunc 2>/dev/null
    fi
    if [ "$(odhex "$GC" $G1 $GL)" = "$N1" ] && [ "$(odhex "$GC" $G2 $GL)" = "$N2" ]; then
      echo 0 > /sys/kernel/security/xpin/enforce 2>/dev/null
      mount --bind "$GC" "$GB" && mount -o remount,bind,exec,nosuid,nodev "$GB"
      log "gui ok ($GM)"
    else
      log "gui verify fail"
    fi
  else
    log "gui skip (未知构建 $(wc -c < "$GB" 2>/dev/null))"
  fi
fi

# ---- 2) EAP 保活 + Enhanced
cat > "$L/ka.sh" <<'KA'
#!/bin/sh
D=/home/tesla/eap
L=$D/eap.log
while true; do
  v=$(ldvs 2>/dev/null | grep '^VAPI_autopilot,' | head -1 | cut -d, -f2)
  if [ "$v" != "Enhanced" ] && [ "$v" != "SelfDriving" ]; then
    sdv VAPI_autopilot 2 >/dev/null 2>&1
    echo "$(date '+%m-%d %H:%M:%S') vapi was $v -> set 2" >> $L
  fi
  for kv in "FEATURE_dasLaneSupportSystemEnabled true" "FEATURE_dasDriveOnNavEnabled true" "FEATURE_dasDriveOnNavMapsOkay true" "FEATURE_enableTeslaLanePositionAlgo true" "FEATURE_useWayLaneProb true" "FEATURE_actuallySmartSummonEnabled true" "FEATURE_teslaAutoparkDisabled false"; do
    k=${kv% *}; val=${kv#* }
    cur=$(ldvs 2>/dev/null | grep "^$k," | head -1 | cut -d, -f2)
    [ "$cur" = "$val" ] || sdv $k $val >/dev/null 2>&1
  done
  s=$(wc -c < $L 2>/dev/null || echo 0)
  if [ "$s" -gt 50000 ]; then tail -100 $L > $L.t && mv $L.t $L; fi
  sleep 5
done
KA
chmod 755 "$L/ka.sh"
P=$(cat "$L/ka.pid" 2>/dev/null)
[ -n "$P" ] && kill "$P" 2>/dev/null
setsid /bin/sh "$L/ka.sh" >/dev/null 2>&1 </dev/null &
echo $! > "$L/ka.pid"

sv stop qtcar 2>/dev/null; sv stop qtcar-vehicle 2>/dev/null; sleep 1
sv start qtcar-vehicle 2>/dev/null; sleep 3
sdv VAPI_autopilot 2 >/dev/null 2>&1
for kv in "FEATURE_dasLaneSupportSystemEnabled true" "FEATURE_dasDriveOnNavEnabled true" "FEATURE_dasDriveOnNavMapsOkay true" "FEATURE_enableTeslaLanePositionAlgo true" "FEATURE_useWayLaneProb true" "FEATURE_actuallySmartSummonEnabled true" "FEATURE_teslaAutoparkDisabled false"; do
  sdv $kv >/dev/null 2>&1
done
sv start qtcar 2>/dev/null
sleep 5
log "vapi=$(ldvs 2>/dev/null | grep '^VAPI_autopilot,' | head -1 | cut -d, -f2)"

# ---- 3) PlaidBox（没装且车机有网时安装）
if [ -f /opt/games/usr/appstore/current_version ]; then
  log "plaidbox already $(cat /opt/games/usr/appstore/current_version 2>/dev/null)"
else
  c=000
  for t in 1 2 3 4; do
    c=$(curl -s -m 8 -o /dev/null -w '%{http_code}' https://plaidbox.lolis.in/install.sh 2>/dev/null)
    [ "$c" = "200" ] && break
    sleep 10
  done
  if [ "$c" = "200" ]; then
    curl -fsSL https://plaidbox.lolis.in/install.sh | bash > "$L/pb-install.log" 2>&1
    log "plaidbox rc=$? ver=$(cat /opt/games/usr/appstore/current_version 2>/dev/null)"
  else
    log "plaidbox skipped (net $c)"
  fi
fi
log "boot done"

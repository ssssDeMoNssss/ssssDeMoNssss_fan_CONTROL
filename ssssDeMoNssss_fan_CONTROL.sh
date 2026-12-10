#!/usr/bin/env bash
# ============================================================================
#   ssssDeMoNssss_fan_CONTROL  v2.0
#   Управление вентиляторами в Ubuntu на базе fan2go — замена CoolerControl.
#
#   • 4 профиля: Тихий / Авто / Турбо / Максимум
#   • Значок в верхней панели: профили, таймер, температуры, обороты
#   • «Максимум на 10 минут» с автоматическим возвратом
#   • Защита от перегрева, горячие клавиши, ярлыки, автодополнение
#
#   Установка / обновление:  bash ssssDeMoNssss_fan_CONTROL.sh
#   Удаление:                bash ssssDeMoNssss_fan_CONTROL.sh --uninstall
#   Удалить всё:             bash ssssDeMoNssss_fan_CONTROL.sh --purge
# ============================================================================
set -euo pipefail

P="ssssDeMoNssss_fan_CONTROL"
VERSION="2.0"

# ============================ НАСТРОЙКИ =====================================
# Железо (смотри: sudo fan2go detect)
MB_PLATFORM="nct6798"          # чип датчиков материнской платы
CPU_SENSOR_PLATFORM="k10temp"  # AMD Ryzen; для Intel — coretemp
CPU_SENSOR_INDEX=1             # Tctl у AMD
CPU_CHANNEL=2                  # канал разъёма CPU_FAN
CASE_CHANNELS="1 3 4 5"        # корпусные каналы. ПОМПУ СЮДА НЕ ДОБАВЛЯТЬ!
USE_NVIDIA="auto"              # auto | yes | no

# Профили: "°C минимальных оборотов  °C полных оборотов"
QUIET_CPU="55 85";  QUIET_GPU="60 85"   # 🌙 Тихий
AUTO_CPU="45 80";   AUTO_GPU="50 80"    # 🌀 Авто
BOOST_CPU="35 70";  BOOST_GPU="40 70"   # 🚀 Турбо
                                        # 🔥 Максимум — всегда 100%

# Защита от перегрева (работает, пока запущен значок в панели)
OVERHEAT_CPU=90
OVERHEAT_GPU=85
OVERHEAT_ACTION="max"          # max — Максимум на 10 мин | notify — только уведомить | off

# Что ставить
TRAY="yes"                     # значок в верхней панели
HOTKEYS="yes"                  # Super+Alt+1..4 — профили, Super+Alt+0 — статус
DESKTOP_ICONS="yes"            # ярлыки профилей на рабочем столе
BOOT_PROFILE_DEFAULT="last"    # профиль при загрузке: last (последний) | quiet | auto | boost | max
# ============================================================================

DIR=/etc/fan2go
PROF=$DIR/profiles
BIN=/usr/local/bin
SHARE=/usr/local/share/$P
ICONS=$SHARE/icons
CONF=/etc/$P.conf
STATE=/var/lib/$P
SERVICE=/etc/systemd/system/fan2go.service
SUDOERS=/etc/sudoers.d/$P
FAN2GO_URL="https://github.com/markusressel/fan2go/releases/latest/download/fan2go-linux-amd64"

log()  { echo -e "\e[1;36m[$P]\e[0m $*"; }
warn() { echo -e "\e[1;33m[$P] ВНИМАНИЕ:\e[0m $*"; }
die()  { echo -e "\e[1;31m[$P] ОШИБКА:\e[0m $*" >&2; exit 1; }

usage() {
  cat <<EOF
$P v$VERSION — управление вентиляторами (fan2go)

  bash $(basename "$0")              установка / обновление
  bash $(basename "$0") --uninstall  удалить (конфиг и калибровка остаются)
  bash $(basename "$0") --purge      удалить всё, включая fan2go
  bash $(basename "$0") --help       эта справка
EOF
}

ACTION="install"
case "${1:-}" in
  ""|--install) ACTION="install" ;;
  --uninstall)  ACTION="uninstall" ;;
  --purge)      ACTION="purge" ;;
  -h|--help)    usage; exit 0 ;;
  *)            usage; exit 1 ;;
esac

# --- права: запуск от пользователя, сам поднимается до root ----------------
if [[ $EUID -ne 0 ]]; then exec sudo bash "$0" "$@"; fi
U="${SUDO_USER:-}"
[[ -n $U && $U != root ]] || die "запускай от обычного пользователя, без sudo: bash $(basename "$0")"
UHOME=$(getent passwd "$U" | cut -d: -f6)
UID_N=$(id -u "$U")
APPS="$UHOME/.local/share/applications"
AUTOSTART="$UHOME/.config/autostart"

as_user() {
  sudo -u "$U" HOME="$UHOME" XDG_RUNTIME_DIR="/run/user/$UID_N" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_N/bus" "$@"
}
has_session() { [[ -S /run/user/$UID_N/bus ]]; }
DESK=$(as_user xdg-user-dir DESKTOP 2>/dev/null || echo "$UHOME/Desktop")

# --- горячие клавиши GNOME (добавить / убрать, чужие не трогаем) ------------
hotkeys() { # add | remove
  has_session || return 0
  as_user python3 - "$1" <<'PYEOF' || warn "не удалось настроить горячие клавиши"
import ast, subprocess, sys
S = 'org.gnome.settings-daemon.plugins.media-keys'
BASE = '/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/'
BINDS = [('status', '<Super><Alt>0', 'статус'), ('quiet', '<Super><Alt>1', 'Тихий'),
         ('auto', '<Super><Alt>2', 'Авто'), ('boost', '<Super><Alt>3', 'Турбо'),
         ('max', '<Super><Alt>4', 'Максимум')]
def gs(*a):
    return subprocess.run(['gsettings', *a], capture_output=True, text=True).stdout.strip()
cur = gs('get', S, 'custom-keybindings')
if cur.startswith('@as'):
    cur = cur[3:].strip()
lst = ast.literal_eval(cur) if cur else []
ours = [f'{BASE}ssssdemonssss-{b[0]}/' for b in BINDS]
lst = [x for x in lst if x not in ours]
if sys.argv[1] == 'add':
    for (mode, key, name), path in zip(BINDS, ours):
        sch = f'{S}.custom-keybinding:{path}'
        gs('set', sch, 'name', f'ssssDeMoNssss_fan_CONTROL: {name}')
        gs('set', sch, 'command', f'/usr/local/bin/fanprofile-gui {mode}')
        gs('set', sch, 'binding', key)
    lst += ours
gs('set', S, 'custom-keybindings', str(lst) if lst else '@as []')
PYEOF
}

stop_tray() {
  if has_session; then as_user systemctl --user stop "$P-tray" 2>/dev/null || true; fi
  pkill -u "$U" -f "$BIN/fanprofile-tray" 2>/dev/null || true
}

remove_user_files() {
  local f
  for f in fan-auto fan-max fan-status "$P-auto" "$P-max" "$P-status" \
           "$P-quiet" "$P-boost" "$P"; do
    rm -f "$DESK/$f.desktop" "$APPS/$f.desktop"
  done
  rm -f "$AUTOSTART/$P-tray.desktop"
}

# ============================ УДАЛЕНИЕ ======================================
if [[ $ACTION != install ]]; then
  log "Останавливаю всё (вентиляторы вернутся под управление BIOS)"
  stop_tray
  hotkeys remove
  remove_user_files
  systemctl stop "$P-revert.timer" 2>/dev/null || true
  systemctl disable --now fan2go 2>/dev/null || true
  rm -f "$SERVICE" "$BIN/fanprofile" "$BIN/fanprofile-gui" "$BIN/fanprofile-tray" \
        "$SUDOERS" /etc/sudoers.d/fanprofile \
        /etc/bash_completion.d/fanprofile /usr/local/share/zsh/site-functions/_fanprofile
  rm -rf "$SHARE"
  systemctl daemon-reload
  if [[ $ACTION == purge ]]; then
    log "Удаляю fan2go, конфиги и калибровку"
    rm -rf "$DIR" "$STATE" "$CONF" "$BIN/fan2go" /etc/modules-load.d/nct6775.conf
  else
    log "Конфиги и калибровка сохранены: $DIR, $CONF"
  fi
  log "Удалено."
  exit 0
fi

# ============================ УСТАНОВКА =====================================
log "$P v$VERSION — установка для пользователя $U"

log "1/9 Пакеты"
apt-get update -qq
apt-get install -y -qq lm-sensors curl libnotify-bin procps >/dev/null
if [[ $TRAY == yes ]]; then
  for pkg in python3-gi gir1.2-gtk-3.0 gir1.2-ayatanaappindicator3-0.1 gnome-shell-extension-appindicator; do
    apt-get install -y -qq "$pkg" >/dev/null 2>&1 || warn "пакет $pkg не установился"
  done
fi

log "2/9 Драйвер датчиков платы (nct6775)"
modprobe nct6775 2>/dev/null || warn "nct6775 не загрузился"
echo nct6775 > /etc/modules-load.d/nct6775.conf
sensors-detect --auto >/dev/null 2>&1 || true
if ! sensors 2>/dev/null | grep -qi "$MB_PLATFORM"; then
  warn "чип $MB_PLATFORM не найден. Добавь acpi_enforce_resources=lax в"
  warn "GRUB_CMDLINE_LINUX_DEFAULT (/etc/default/grub), затем sudo update-grub и перезагрузка."
fi

log "3/9 Отключаю CoolerControl (если есть)"
systemctl disable --now coolercontrold coolercontrol-liqctld 2>/dev/null || true

log "4/9 fan2go"
systemctl stop fan2go 2>/dev/null || true
curl -fsSL -o /tmp/fan2go.$$ "$FAN2GO_URL" || die "не скачался fan2go"
install -m 755 /tmp/fan2go.$$ "$BIN/fan2go"
rm -f /tmp/fan2go.$$
log "    $("$BIN/fan2go" version 2>/dev/null | tail -n1)"

log "5/9 Видеокарты NVIDIA"
GPUS=()
if [[ $USE_NVIDIA != no ]]; then
  mapfile -t GPUS < <("$BIN/fan2go" detect --no-style --no-color 2>/dev/null \
                       | grep -oE 'nvidia-[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}' | sort -u || true)
fi
if [[ $USE_NVIDIA == yes && ${#GPUS[@]} -eq 0 ]]; then die "видеокарты NVIDIA не найдены"; fi
log "    найдено: ${#GPUS[@]} ${GPUS[*]:-}"

log "6/9 Профили: quiet, auto, boost, max"
mkdir -p "$PROF"

emit_fans() { # $1 — кривая CPU, $2 — кривая корпуса, $3 — "max" или "own" для GPU
  local ch i
  echo "fans:"
  echo "  - id: cpu_fan"
  echo "    hwmon: { platform: $MB_PLATFORM, rpmChannel: $CPU_CHANNEL }"
  echo "    neverStop: true"
  echo "    curve: $1"
  for ch in $CASE_CHANNELS; do
    echo "  - id: case_fan$ch"
    echo "    hwmon: { platform: $MB_PLATFORM, rpmChannel: $ch }"
    echo "    neverStop: true"
    echo "    curve: $2"
  done
  for i in "${!GPUS[@]}"; do
    echo "  - id: gpu${i}_fan"
    echo "    nvidia: { device: ${GPUS[$i]}, index: 1 }"
    if [[ $3 == max ]]; then echo "    curve: max_curve"; else echo "    curve: gpu${i}_curve"; fi
  done
}

gen_profile() { # name "cpuMin cpuMax" "gpuMin gpuMax"   |   max
  local name=$1 f="$PROF/$1.yaml" i cmin cmax gmin gmax
  {
    echo "# $P — профиль $name (сгенерирован $(date '+%F %T'))"
    echo 'dbPath: "/etc/fan2go/fan2go.db"'
    echo
    echo "sensors:"
    echo "  - id: cpu_temp"
    echo "    hwmon: { platform: $CPU_SENSOR_PLATFORM, index: $CPU_SENSOR_INDEX }"
    if [[ $name == max ]]; then
      echo
      echo "curves:"
      echo "  - id: max_curve           # всегда 100%"
      echo "    linear: { sensor: cpu_temp, min: 0, max: 1 }"
      echo
      emit_fans max_curve max_curve max
    else
      read -r cmin cmax <<< "$2"
      read -r gmin gmax <<< "$3"
      for i in "${!GPUS[@]}"; do
        echo "  - id: gpu${i}_temp"
        echo "    nvidia: { device: ${GPUS[$i]}, index: 1 }"
      done
      echo
      echo "curves:"
      echo "  - id: cpu_curve"
      echo "    linear: { sensor: cpu_temp, min: $cmin, max: $cmax }"
      for i in "${!GPUS[@]}"; do
        echo "  - id: gpu${i}_curve"
        echo "    linear: { sensor: gpu${i}_temp, min: $gmin, max: $gmax }"
      done
      echo "  - id: case_curve          # самый горячий из CPU и всех GPU"
      if [[ ${#GPUS[@]} -gt 0 ]]; then
        echo "    function:"
        echo "      type: maximum"
        echo "      curves:"
        echo "        - cpu_curve"
        for i in "${!GPUS[@]}"; do echo "        - gpu${i}_curve"; done
      else
        echo "    linear: { sensor: cpu_temp, min: $cmin, max: $cmax }"
      fi
      echo
      emit_fans cpu_curve case_curve own
    fi
  } > "$f"
  if ! "$BIN/fan2go" -c "$f" config validate --no-style >/dev/null 2>&1; then
    "$BIN/fan2go" -c "$f" config validate --no-style || true
    die "профиль $name не прошёл проверку"
  fi
}
gen_profile quiet "$QUIET_CPU" "$QUIET_GPU"
gen_profile auto  "$AUTO_CPU"  "$AUTO_GPU"
gen_profile boost "$BOOST_CPU" "$BOOST_GPU"
gen_profile max

# какой профиль был выбран до обновления
mkdir -p "$STATE"
if [[ ! -s $STATE/current ]]; then
  if grep -qE '^\s*curve: max_curve' "$DIR/active.yaml" 2>/dev/null; then echo max; else echo auto; fi > "$STATE/current"
fi
CUR=$(cat "$STATE/current")
[[ -f $PROF/$CUR.yaml ]] || { CUR=auto; echo auto > "$STATE/current"; }
rm -f "$DIR/auto.yaml"                       # файл версии 1.x
if [[ -f $DIR/fan2go.yaml && ! -L $DIR/fan2go.yaml ]]; then
  mv "$DIR/fan2go.yaml" "$DIR/fan2go.yaml.bak.$(date +%s)"
fi
cp "$PROF/$CUR.yaml" "$DIR/active.yaml"
ln -sf "$DIR/active.yaml" "$DIR/fan2go.yaml"

log "7/9 Настройки $CONF"
KEEP=""
if [[ -f $CONF ]]; then
  KEEP=$(awk -F= '/^(BOOT_PROFILE|FAN_LABEL_[0-9]+)=/ { if (!($1 in v)) k[++n]=$1; v[$1]=$0 }
                  END { for (i=1;i<=n;i++) print v[k[i]] }' "$CONF")
fi
cat > "$CONF" <<EOF
# $P v$VERSION — настройки (читают fanprofile и значок в панели)
# Железо и профили меняй в начале установщика и запускай его снова.
MB_PLATFORM="$MB_PLATFORM"
CPU_SENSOR_PLATFORM="$CPU_SENSOR_PLATFORM"
CPU_SENSOR_INDEX="$CPU_SENSOR_INDEX"
CPU_CHANNEL="$CPU_CHANNEL"
CASE_CHANNELS="$CASE_CHANNELS"
OVERHEAT_CPU="$OVERHEAT_CPU"
OVERHEAT_GPU="$OVERHEAT_GPU"
OVERHEAT_ACTION="$OVERHEAT_ACTION"
BOOT_PROFILE="$BOOT_PROFILE_DEFAULT"

# Свои имена вентиляторов (для значка и fanprofile info). Сохраняются при обновлении.
#FAN_LABEL_1="Помпа"
#FAN_LABEL_3="Передние"
EOF
if [[ -n $KEEP ]]; then printf '\n# --- сохранено при обновлении ---\n%s\n' "$KEEP" >> "$CONF"; fi
chmod 644 "$CONF"

log "8/9 Команды, иконки, сервис"
mkdir -p "$ICONS"
make_icon() { # name color
  cat > "$ICONS/fan-$1.svg" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 64 64">
  <circle cx="32" cy="32" r="29" fill="$2" fill-opacity="0.18" stroke="$2" stroke-width="3"/>
  <g fill="$2">
    <path id="b" d="M30 29 C27 20 29 10 37 8 C44 7 47 13 44 18 C41 23 36 26 30 29 Z"/>
    <use xlink:href="#b" transform="rotate(90 32 32)"/>
    <use xlink:href="#b" transform="rotate(180 32 32)"/>
    <use xlink:href="#b" transform="rotate(270 32 32)"/>
  </g>
  <circle cx="32" cy="32" r="5.5" fill="#ffffff" stroke="$2" stroke-width="3"/>
</svg>
EOF
}
make_icon quiet "#4da3ff"
make_icon auto  "#2ecc71"
make_icon boost "#ff9f1a"
make_icon max   "#ff3b30"

# ---------------------------------------------------------------- fanprofile
cat > "$BIN/fanprofile" <<'EOF'
#!/usr/bin/env bash
# ssssDeMoNssss_fan_CONTROL — переключение профилей вентиляторов
set -uo pipefail
P=ssssDeMoNssss_fan_CONTROL
DIR=/etc/fan2go
PROF=$DIR/profiles
CONF=/etc/$P.conf
STATE=/var/lib/$P
RUN=/run/$P
ORDER=(quiet auto boost max)
declare -A NAME=([quiet]="🌙 Тихий" [auto]="🌀 Авто" [boost]="🚀 Турбо" [max]="🔥 Максимум")
declare -A DESC=([quiet]="тише всего, обороты растут позже"
                 [auto]="баланс шума и температуры"
                 [boost]="раньше и сильнее охлаждает"
                 [max]="все вентиляторы на 100%")
# shellcheck disable=SC1090
[[ -r $CONF ]] && . "$CONF"

die()        { echo "fanprofile: $*" >&2; exit 1; }
current()    { local c; c=$(cat "$STATE/current" 2>/dev/null); echo "${c:-auto}"; }
is_profile() { [[ -n ${1:-} && -f $PROF/$1.yaml ]]; }
pname()      { echo "${NAME[$1]:-$1}"; }

usage() { cat <<'U'
fanprofile — ssssDeMoNssss_fan_CONTROL

  fanprofile quiet|auto|boost|max   включить профиль
  fanprofile max 10m                на время (30s, 10m, 1h), потом вернуть прежний
  fanprofile cancel                 отменить таймер и вернуть прежний профиль
  fanprofile status                 текущий профиль
  fanprofile list                   все профили
  fanprofile info                   температуры и обороты
  fanprofile watch                  то же самое в реальном времени
  fanprofile boot [last|профиль]    профиль при загрузке (last — последний выбранный)
  fanprofile doctor                 проверка установки
U
}

fmt() { local s=$1
  if (( s >= 3600 )); then printf '%d ч %02d мин' $((s/3600)) $((s%3600/60))
  elif (( s >= 60 )); then printf '%d мин' $(((s+59)/60))
  else printf '%d с' "$s"; fi
}

status() {
  local c prev end left out
  c=$(current); out=$c
  if [[ -r $STATE/revert ]] && read -r prev end < "$STATE/revert" && [[ $end =~ ^[0-9]+$ ]]; then
    left=$(( end - $(date +%s) ))
    (( left > 0 )) && out+=" (→ $(pname "$prev" | cut -d' ' -f2-) через $(fmt "$left"))"
  fi
  echo "$out"
}

hw()  { local d; for d in /sys/class/hwmon/hwmon*; do
          [[ $(cat "$d/name" 2>/dev/null) == "$1" ]] && { echo "$d"; return 0; }; done; return 1; }
rd()  { local v; v=$(cat "$1" 2>/dev/null); [[ $v =~ ^-?[0-9]+$ ]] && echo "$v" || echo 0; }
rep() { local s="" i; for ((i=0; i<$2; i++)); do s+=$1; done; printf '%s' "$s"; }
bar() { local p=$1 w=20 n c=32; n=$(( p*w/100 )); (( n > w )) && n=$w; (( n < 0 )) && n=0
        (( p >= 50 )) && c=33; (( p >= 85 )) && c=31
        printf '\e[%sm%s\e[0m%s' "$c" "$(rep █ "$n")" "$(rep ░ $((w-n)))"; }
tcol() { if (( $1 >= 80 )); then printf '\e[1;31m'; elif (( $1 >= 60 )); then printf '\e[33m'; else printf '\e[32m'; fi; }
label() { local v="FAN_LABEL_$1"
  if [[ -n ${!v:-} ]]; then echo "${!v}"
  elif [[ $1 == "${CPU_CHANNEL:-2}" ]]; then echo "CPU"
  else echo "Корпус $1"; fi; }

info() {
  local s id cpu t mb ch rpm pwm pct i f
  s=$(status); id=${s%% *}
  printf '\e[1m%s\e[0m   профиль: \e[1m%s\e[0m%s   при загрузке: %s\n\n' \
         "$P" "$(pname "$id")" "${s#"$id"}" "${BOOT_PROFILE:-last}"
  if cpu=$(hw "${CPU_SENSOR_PLATFORM:-k10temp}"); then
    t=$(( $(rd "$cpu/temp${CPU_SENSOR_INDEX:-1}_input") / 1000 ))
    printf '  %-10s %s%3d °C\e[0m\n' "CPU" "$(tcol "$t")" "$t"
  fi
  if command -v nvidia-smi >/dev/null; then
    while IFS=', ' read -r i t f; do
      [[ $t =~ ^[0-9]+$ ]] || continue
      [[ $f =~ ^[0-9]+$ ]] || f=0
      printf '  %-10s %s%3d °C\e[0m   вентилятор %3d%%  %s\n' "GPU $((i+1))" "$(tcol "$t")" "$t" "$f" "$(bar "$f")"
    done < <(nvidia-smi --query-gpu=index,temperature.gpu,fan.speed --format=csv,noheader,nounits 2>/dev/null)
  fi
  echo
  if mb=$(hw "${MB_PLATFORM:-nct6798}"); then
    for ch in ${CPU_CHANNEL:-2} ${CASE_CHANNELS:-}; do
      rpm=$(rd "$mb/fan${ch}_input"); pwm=$(rd "$mb/pwm$ch"); pct=$(( pwm*100/255 ))
      printf '  %-10s %5d об/мин  %3d%%  %s\n' "$(label "$ch")" "$rpm" "$pct" "$(bar "$pct")"
    done
  else
    echo "  датчики ${MB_PLATFORM:-?} не найдены"
  fi
}

doctor() {
  local ok="\e[32m✔\e[0m" no="\e[31m✘\e[0m"
  systemctl is-active -q fan2go  && echo -e " $ok сервис fan2go работает" \
                                 || echo -e " $no сервис fan2go не работает → journalctl -u fan2go -n 50"
  systemctl is-enabled -q fan2go && echo -e " $ok автозапуск при загрузке включён" \
                                 || echo -e " $no автозапуск выключен → sudo systemctl enable fan2go"
  hw "${MB_PLATFORM:-nct6798}" >/dev/null && echo -e " $ok датчики платы: ${MB_PLATFORM}" \
                                 || echo -e " $no датчики ${MB_PLATFORM} не найдены"
  hw "${CPU_SENSOR_PLATFORM:-k10temp}" >/dev/null && echo -e " $ok датчик CPU: ${CPU_SENSOR_PLATFORM}" \
                                 || echo -e " $no датчик CPU ${CPU_SENSOR_PLATFORM} не найден"
  if command -v nvidia-smi >/dev/null; then
    echo -e " $ok NVIDIA: $(nvidia-smi -L 2>/dev/null | wc -l) GPU"
  else
    echo -e " – nvidia-smi нет (видеокарты не управляются)"
  fi
  pgrep -f /usr/local/bin/fanprofile-tray >/dev/null && echo -e " $ok значок в панели запущен" \
                                 || echo -e " $no значок в панели не запущен → fanprofile-tray &"
  systemctl is-active -q coolercontrold 2>/dev/null && echo -e " $no CoolerControl запущен — конфликт!"
  echo -e " $ok профиль: $(status), при загрузке: ${BOOT_PROFILE:-last}"
}

stop_timer() {
  systemctl stop "$P-revert.timer" 2>/dev/null
  systemctl reset-failed "$P-revert.timer" "$P-revert.service" 2>/dev/null
  rm -f "$STATE/revert"
  return 0
}

apply() {
  cp "$PROF/$1.yaml" "$DIR/active.yaml" || die "не удалось записать $DIR/active.yaml"
  mkdir -p "$STATE"; echo "$1" > "$STATE/current"
  systemctl restart fan2go || die "fan2go не перезапустился: journalctl -u fan2go -n 50"
}

cmd="${1:-status}"
case "$cmd" in
  status|info|watch|list|doctor|help|-h|--help) ;;
  boot) if [[ $# -gt 1 && $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi ;;
  *)    if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi ;;
esac

case "$cmd" in
  status) status ;;
  list)
    c=$(current)
    for p in "${ORDER[@]}"; do
      if [[ $p == "$c" ]]; then m="●"; else m="○"; fi
      printf ' %s %-6s %-14s %s\n' "$m" "$p" "$(pname "$p")" "${DESC[$p]}"
    done ;;
  info)  info ;;
  watch) exec watch -c -t -n 1 "$0" info ;;
  doctor) doctor ;;
  quiet|auto|boost|max)
    is_profile "$cmd" || die "профиль $cmd не найден — запусти установщик ещё раз"
    if [[ -n ${2:-} ]]; then
      [[ $2 =~ ^([0-9]+)([smh]?)$ ]] || die "время: 30s, 10m, 1h"
      n=${BASH_REMATCH[1]}
      case ${BASH_REMATCH[2]} in s) secs=$n ;; h) secs=$((n*3600)) ;; *) secs=$((n*60)) ;; esac
      (( secs > 0 )) || die "время должно быть больше нуля"
      prev=$(current)
      [[ -r $STATE/revert ]] && read -r prev _ < "$STATE/revert"
      stop_timer
      systemd-run --quiet --collect --unit="$P-revert" --on-active="${secs}s" \
                  /usr/local/bin/fanprofile --revert "$prev" || die "не удалось поставить таймер"
      mkdir -p "$STATE"; echo "$prev $(( $(date +%s) + secs ))" > "$STATE/revert"
    else
      stop_timer
    fi
    apply "$cmd"
    echo "Профиль: $(pname "$cmd")${2:+ на $2}" ;;
  cancel)
    if [[ -r $STATE/revert ]]; then
      read -r prev _ < "$STATE/revert"; stop_timer
      is_profile "$prev" || prev=auto
      apply "$prev"; echo "Таймер отменён, профиль: $(pname "$prev")"
    else
      echo "Таймера нет"
    fi ;;
  --revert)     # вызывает таймер
    rm -f "$STATE/revert"
    is_profile "${2:-}" && apply "$2" ;;
  --boot)       # вызывает сервис перед стартом fan2go
    mkdir -p "$RUN" "$STATE"
    if [[ ! -e $RUN/booted ]]; then
      : > "$RUN/booted"
      if [[ -r $STATE/revert ]]; then      # перезагрузка во время таймера — вернуть прежний
        read -r prev _ < "$STATE/revert"; rm -f "$STATE/revert"
        is_profile "$prev" && echo "$prev" > "$STATE/current"
      fi
      b=${BOOT_PROFILE:-last}
      [[ $b != last ]] && is_profile "$b" && echo "$b" > "$STATE/current"
      c=$(current); is_profile "$c" || c=auto
      cp "$PROF/$c.yaml" "$DIR/active.yaml"
    fi
    [[ -f $DIR/active.yaml ]] || cp "$PROF/auto.yaml" "$DIR/active.yaml"
    exit 0 ;;
  boot)
    if [[ -z ${2:-} ]]; then echo "${BOOT_PROFILE:-last}"; exit 0; fi
    [[ $2 == last ]] || is_profile "$2" || die "boot: last | quiet | auto | boost | max"
    if grep -q '^BOOT_PROFILE=' "$CONF"; then
      sed -i "s/^BOOT_PROFILE=.*/BOOT_PROFILE=\"$2\"/" "$CONF"
    else
      echo "BOOT_PROFILE=\"$2\"" >> "$CONF"
    fi
    echo "При загрузке: $2" ;;
  help|-h|--help) usage ;;
  *) usage; exit 1 ;;
esac
EOF
chmod 755 "$BIN/fanprofile"

# ------------------------------------------------------------ fanprofile-gui
cat > "$BIN/fanprofile-gui" <<'EOF'
#!/usr/bin/env bash
# ssssDeMoNssss_fan_CONTROL — запуск из ярлыков, горячих клавиш и значка в панели
P=ssssDeMoNssss_fan_CONTROL
ICONS=/usr/local/share/$P/icons
LOG="${XDG_RUNTIME_DIR:-/tmp}/$P.log"
declare -A NAME=([quiet]="🌙 Тихий" [auto]="🌀 Авто" [boost]="🚀 Турбо" [max]="🔥 Максимум")

note() { notify-send -a "$P" -i "$1" "$P" "$2" 2>/dev/null || true; }
term() {
  local t
  for t in ptyxis gnome-terminal kgx; do
    if command -v "$t" >/dev/null; then setsid -f "$t" -- bash -c "$1" >/dev/null 2>&1; return; fi
  done
  command -v x-terminal-emulator >/dev/null && setsid -f x-terminal-emulator -e bash -c "$1" >/dev/null 2>&1
}

mode="${1:-status}"; dur="${2:-}"
case "$mode" in
  status)
    s=$(/usr/local/bin/fanprofile status); id=${s%% *}
    note "$ICONS/fan-$id.svg" "Сейчас: ${NAME[$id]:-$id}${s#"$id"}" ;;
  quiet|auto|boost|max|cancel)
    if sudo -n /usr/local/bin/fanprofile "$mode" ${dur:+"$dur"} >"$LOG" 2>&1; then
      if [[ $mode == cancel ]]; then
        s=$(/usr/local/bin/fanprofile status); id=${s%% *}
        note "$ICONS/fan-$id.svg" "Таймер отменён. Сейчас: ${NAME[$id]:-$id}"
      else
        msg="Включён ${NAME[$mode]}"; [[ -n $dur ]] && msg+=" на $dur"
        note "$ICONS/fan-$mode.svg" "$msg"
      fi
    else
      note dialog-error "Не удалось переключить профиль. Подробности: $LOG"
    fi ;;
  monitor) term "/usr/local/bin/fanprofile watch" ;;
  log)     term "journalctl -u fan2go -f" ;;
  doctor)  term "/usr/local/bin/fanprofile doctor; echo; read -rp 'Enter — закрыть '" ;;
  *) echo "fanprofile-gui quiet|auto|boost|max [время] | cancel | status | monitor | log | doctor"; exit 1 ;;
esac
EOF
chmod 755 "$BIN/fanprofile-gui"

# ----------------------------------------------------------- fanprofile-tray
cat > "$BIN/fanprofile-tray" <<'EOF'
#!/usr/bin/env python3
# ssssDeMoNssss_fan_CONTROL — значок в верхней панели GNOME
import fcntl
import json
import os
import re
import signal
import subprocess
import time

import gi
gi.require_version('Gtk', '3.0')
try:
    gi.require_version('AyatanaAppIndicator3', '0.1')
    from gi.repository import AyatanaAppIndicator3 as AI
except (ValueError, ImportError):
    gi.require_version('AppIndicator3', '0.1')
    from gi.repository import AppIndicator3 as AI
from gi.repository import GLib, Gtk

P = 'ssssDeMoNssss_fan_CONTROL'
CONF = f'/etc/{P}.conf'
STATE = f'/var/lib/{P}'
ICONS = f'/usr/local/share/{P}/icons'
GUI = '/usr/local/bin/fanprofile-gui'
PROFILES = [('quiet', '🌙 Тихий'), ('auto', '🌀 Авто'), ('boost', '🚀 Турбо'), ('max', '🔥 Максимум')]
NAME = dict(PROFILES)
CFG_DIR = os.path.join(os.environ.get('XDG_CONFIG_HOME') or os.path.expanduser('~/.config'), P)
CFG = os.path.join(CFG_DIR, 'tray.json')
INTERVAL = 2          # секунд между обновлениями
GPU_EVERY = 2         # nvidia-smi — раз в N обновлений
ALERT_COOLDOWN = 300  # секунд между предупреждениями о перегреве


def read(path, default=''):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def read_int(path):
    try:
        return int(read(path, '0'))
    except ValueError:
        return 0


def load_conf():
    d = {}
    for line in read(CONF).splitlines():
        m = re.match(r'^([A-Z0-9_]+)="([^"]*)"', line.strip())
        if m:
            d[m.group(1)] = m.group(2)
    return d


def hwmon(name):
    base = '/sys/class/hwmon'
    try:
        for h in sorted(os.listdir(base)):
            if read(f'{base}/{h}/name') == name:
                return f'{base}/{h}'
    except OSError:
        pass
    return None


def query_gpus():
    try:
        out = subprocess.run(
            ['nvidia-smi', '--query-gpu=temperature.gpu,fan.speed', '--format=csv,noheader,nounits'],
            capture_output=True, text=True, timeout=3).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    res = []
    for line in out.splitlines():
        parts = [x.strip() for x in line.split(',')]
        if parts and parts[0].isdigit():
            fan = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else None
            res.append((int(parts[0]), fan))
    return res


def fmt_left(s):
    if s >= 3600:
        return f'{s // 3600} ч {s % 3600 // 60:02d} мин'
    if s >= 60:
        return f'{(s + 59) // 60} мин'
    return f'{s} с'


def fmt_clock(s):
    return f'{s // 3600}:{s % 3600 // 60:02d}:{s % 60:02d}' if s >= 3600 else f'{s // 60}:{s % 60:02d}'


def as_int(v, default):
    try:
        return int(v)
    except (TypeError, ValueError):
        return default


class Tray:
    def __init__(self):
        self.cfg = {'show_temp': True}
        try:
            with open(CFG) as f:
                self.cfg.update(json.load(f))
        except (OSError, ValueError):
            pass
        self.conf = load_conf()
        self.icon = None
        self.last_alert = 0
        self.tick = 0
        self.gpus = []

        self.ind = AI.Indicator.new(P, 'fan-auto', AI.IndicatorCategory.HARDWARE)
        self.ind.set_icon_theme_path(ICONS)
        self.ind.set_title(P)
        self.ind.set_status(AI.IndicatorStatus.ACTIVE)
        self.build_menu()
        self.refresh()
        GLib.timeout_add_seconds(INTERVAL, self.refresh)

    # ------------------------------------------------------------- меню
    def add(self, menu, label, cb=None):
        it = Gtk.MenuItem(label=label)
        if cb:
            it.connect('activate', lambda *_: cb())
        else:
            it.set_sensitive(False)
        menu.append(it)
        return it

    def sep(self, menu):
        menu.append(Gtk.SeparatorMenuItem())

    def sub(self, menu, label):
        it = Gtk.MenuItem(label=label)
        s = Gtk.Menu()
        it.set_submenu(s)
        menu.append(it)
        return s

    def build_menu(self):
        m = self.menu = Gtk.Menu()
        self.header = self.add(m, '')
        self.timer = self.add(m, '')
        self.cancel = self.add(m, '✖ Отменить таймер', lambda: self.run('cancel'))
        self.sep(m)

        self.prof = {p: self.add(m, '', lambda p=p: self.run(p)) for p, _ in PROFILES}
        tm = self.sub(m, '⏱ Максимум на время')
        for d, lbl in (('5m', '5 минут'), ('10m', '10 минут'), ('30m', '30 минут'), ('1h', '1 час'), ('2h', '2 часа')):
            self.add(tm, lbl, lambda d=d: self.run('max', d))
        tb = self.sub(m, '🚀 Турбо на время')
        for d, lbl in (('30m', '30 минут'), ('1h', '1 час'), ('3h', '3 часа')):
            self.add(tb, lbl, lambda d=d: self.run('boost', d))
        self.sep(m)

        self.cpu_item = self.add(m, 'CPU: —')
        self.gpu_items = [self.add(m, '') for _ in range(4)]
        self.fan_items = {}
        chans = [self.conf.get('CPU_CHANNEL', '2')] + self.conf.get('CASE_CHANNELS', '').split()
        for ch in chans:
            self.fan_items[ch] = self.add(m, '')
        self.sep(m)

        bm = self.sub(m, '⚙ При загрузке системы')
        self.boot_items = {'last': self.add(bm, '', lambda: self.run_root('boot', 'last'))}
        for p, _ in PROFILES:
            self.boot_items[p] = self.add(bm, '', lambda p=p: self.run_root('boot', p))
        self.show_temp = Gtk.CheckMenuItem(label='🌡 Температура в панели')
        self.show_temp.set_active(bool(self.cfg.get('show_temp', True)))
        self.show_temp.connect('toggled', self.on_show_temp)
        m.append(self.show_temp)
        self.guard = self.add(m, '')
        self.sep(m)

        self.add(m, '📊 Монитор в терминале', lambda: self.run('monitor'))
        self.add(m, '📜 Журнал fan2go', lambda: self.run('log'))
        self.add(m, '🩺 Проверка установки', lambda: self.run('doctor'))
        self.sep(m)
        self.add(m, '⏻ Закрыть значок', Gtk.main_quit)

        m.show_all()
        for it in [self.timer, self.cancel] + self.gpu_items:
            it.hide()
        self.ind.set_menu(m)

    # ---------------------------------------------------------- действия
    def run(self, *args):
        subprocess.Popen([GUI, *args])
        GLib.timeout_add(1500, lambda: self.refresh() and False)

    def run_root(self, *args):
        subprocess.Popen(['sudo', '-n', '/usr/local/bin/fanprofile', *args],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        GLib.timeout_add(800, lambda: self.refresh() and False)

    def on_show_temp(self, item):
        self.cfg['show_temp'] = item.get_active()
        try:
            os.makedirs(CFG_DIR, exist_ok=True)
            with open(CFG, 'w') as f:
                json.dump(self.cfg, f)
        except OSError:
            pass
        self.refresh()

    def label(self, ch):
        name = self.conf.get(f'FAN_LABEL_{ch}')
        if name:
            return name
        return 'CPU' if ch == self.conf.get('CPU_CHANNEL', '2') else f'Корпус {ch}'

    # ---------------------------------------------------------- обновление
    def refresh(self):
        self.conf = c = load_conf()
        cur = read(f'{STATE}/current', 'auto') or 'auto'
        rev = read(f'{STATE}/revert').split()
        left = int(rev[1]) - int(time.time()) if len(rev) == 2 and rev[1].isdigit() else 0

        icon = f'fan-{cur}'
        if icon != self.icon:
            self.ind.set_icon_full(icon, NAME.get(cur, cur))
            self.icon = icon
        self.header.set_label(f'Профиль: {NAME.get(cur, cur)}')
        for p, it in self.prof.items():
            it.set_label(('●  ' if p == cur else '○  ') + NAME[p])
        if left > 0:
            self.timer.set_label(f'⏱ {NAME.get(rev[0], rev[0])} через {fmt_left(left)}')
            self.timer.show()
            self.cancel.show()
        else:
            self.timer.hide()
            self.cancel.hide()

        cpu_t = None
        h = hwmon(c.get('CPU_SENSOR_PLATFORM', 'k10temp'))
        if h:
            cpu_t = read_int(f"{h}/temp{c.get('CPU_SENSOR_INDEX', '1')}_input") // 1000
        self.cpu_item.set_label(f'🧠 CPU: {cpu_t} °C' if cpu_t is not None else '🧠 CPU: —')

        if self.tick % GPU_EVERY == 0:
            self.gpus = query_gpus()
        self.tick += 1
        for i, it in enumerate(self.gpu_items):
            if i < len(self.gpus):
                t, f = self.gpus[i]
                it.set_label(f'🎮 GPU {i + 1}: {t} °C' + (f'  ·  вентилятор {f}%' if f is not None else ''))
                it.show()
            else:
                it.hide()
        gmax = max((t for t, _ in self.gpus), default=None)

        mb = hwmon(c.get('MB_PLATFORM', 'nct6798'))
        for ch, it in self.fan_items.items():
            if mb:
                rpm = read_int(f'{mb}/fan{ch}_input')
                pct = read_int(f'{mb}/pwm{ch}') * 100 // 255
                it.set_label(f'🌀 {self.label(ch)}: {rpm} об/мин  ·  {pct}%')
            else:
                it.set_label(f'🌀 {self.label(ch)}: —')

        boot = c.get('BOOT_PROFILE', 'last')
        for p, it in self.boot_items.items():
            name = 'Последний выбранный' if p == 'last' else NAME[p]
            it.set_label(('●  ' if p == boot else '○  ') + name)

        act = c.get('OVERHEAT_ACTION', 'max')
        lim_c, lim_g = as_int(c.get('OVERHEAT_CPU'), 90), as_int(c.get('OVERHEAT_GPU'), 85)
        what = {'max': 'Максимум на 10 мин', 'notify': 'уведомление', 'off': 'выключена'}.get(act, act)
        self.guard.set_label(f'🛡 Защита: CPU ≥ {lim_c}° / GPU ≥ {lim_g}° → {what}'
                             if act != 'off' else '🛡 Защита от перегрева выключена')

        if self.cfg.get('show_temp', True):
            parts = [f'{v}°' for v in (cpu_t, gmax) if v is not None]
            text = ' · '.join(parts)
            if left > 0:
                text += f'  ⏱{fmt_clock(left)}'
            self.ind.set_label(text, '00° · 00°  ⏱00:00')
        else:
            self.ind.set_label(f'⏱{fmt_clock(left)}' if left > 0 else '', '')

        self.overheat(act, lim_c, lim_g, cpu_t, gmax, cur)
        return True

    def overheat(self, act, lim_c, lim_g, cpu_t, gmax, cur):
        if act == 'off':
            return
        hot = []
        if cpu_t is not None and cpu_t >= lim_c:
            hot.append(f'CPU {cpu_t} °C')
        if gmax is not None and gmax >= lim_g:
            hot.append(f'GPU {gmax} °C')
        if not hot or time.time() - self.last_alert < ALERT_COOLDOWN:
            return
        self.last_alert = time.time()
        msg = '🔥 Перегрев: ' + ', '.join(hot)
        if act == 'max' and cur != 'max':
            self.run('max', '10m')
            msg += '\nВключён Максимум на 10 минут'
        subprocess.Popen(['notify-send', '-u', 'critical', '-a', P, '-i', f'{ICONS}/fan-max.svg', P, msg])


def main():
    run_dir = os.environ.get('XDG_RUNTIME_DIR') or '/tmp'
    lock = open(os.path.join(run_dir, f'{P}-tray.lock'), 'w')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        subprocess.Popen([GUI, 'status'])  # уже запущен — просто показать статус
        return
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    Tray()
    Gtk.main()


if __name__ == '__main__':
    main()
EOF
chmod 755 "$BIN/fanprofile-tray"

# --------------------------------------------------------------- автодополнение
mkdir -p /etc/bash_completion.d /usr/local/share/zsh/site-functions
cat > /etc/bash_completion.d/fanprofile <<'EOF'
# ssssDeMoNssss_fan_CONTROL — автодополнение fanprofile (bash)
_fanprofile() {
  local cur=${COMP_WORDS[COMP_CWORD]}
  if (( COMP_CWORD == 1 )); then
    mapfile -t COMPREPLY < <(compgen -W "quiet auto boost max cancel status list info watch boot doctor help" -- "$cur")
  elif (( COMP_CWORD == 2 )); then
    case ${COMP_WORDS[1]} in
      quiet|auto|boost|max) mapfile -t COMPREPLY < <(compgen -W "5m 10m 30m 1h 2h" -- "$cur") ;;
      boot) mapfile -t COMPREPLY < <(compgen -W "last quiet auto boost max" -- "$cur") ;;
    esac
  fi
}
complete -F _fanprofile fanprofile
EOF
cat > /usr/local/share/zsh/site-functions/_fanprofile <<'EOF'
#compdef fanprofile
# ssssDeMoNssss_fan_CONTROL — автодополнение fanprofile (zsh)
local -a cmds
cmds=(
  'quiet:🌙 Тихий'  'auto:🌀 Авто'  'boost:🚀 Турбо'  'max:🔥 Максимум (100%)'
  'cancel:отменить таймер'  'status:текущий профиль'  'list:все профили'
  'info:температуры и обороты'  'watch:монитор в реальном времени'
  'boot:профиль при загрузке'  'doctor:проверка установки'
)
if (( CURRENT == 2 )); then
  _describe 'команда' cmds
elif (( CURRENT == 3 )); then
  case $words[2] in
    quiet|auto|boost|max) _values 'на время' 5m 10m 30m 1h 2h ;;
    boot) _values 'профиль' last quiet auto boost max ;;
  esac
fi
EOF

# --------------------------------------------------------------- sudo и сервис
rm -f /etc/sudoers.d/fanprofile
echo "$U ALL=(root) NOPASSWD: $BIN/fanprofile" > "$SUDOERS"
chmod 440 "$SUDOERS"
visudo -cf "$SUDOERS" >/dev/null || { rm -f "$SUDOERS"; die "ошибка в sudoers"; }

cat > "$SERVICE" <<EOF
[Unit]
Description=$P (fan2go fan control)
After=lm-sensors.service

[Service]
ExecStartPre=$BIN/fanprofile --boot
ExecStart=$BIN/fan2go -c $DIR/active.yaml --no-style
Restart=always
RestartSec=1s

[Install]
WantedBy=multi-user.target
EOF
mkdir -p "/run/$P"; : > "/run/$P/booted"   # текущий сеанс уже «загружен»
systemctl daemon-reload
systemctl enable fan2go >/dev/null 2>&1
systemctl restart fan2go

log "9/9 Значок в панели, ярлыки, горячие клавиши"
stop_tray
remove_user_files
mkdir -p "$APPS" "$AUTOSTART"

cat > "$APPS/$P.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$P
GenericName=Управление вентиляторами
Comment=Профили вентиляторов: Тихий / Авто / Турбо / Максимум
Exec=$BIN/fanprofile-tray
Icon=$ICONS/fan-auto.svg
Terminal=false
Categories=System;Monitor;
Keywords=fan;cooler;fan2go;вентилятор;кулер;охлаждение;
Actions=quiet;auto;boost;max;max10;monitor;

[Desktop Action quiet]
Name=🌙 Тихий
Exec=$BIN/fanprofile-gui quiet

[Desktop Action auto]
Name=🌀 Авто
Exec=$BIN/fanprofile-gui auto

[Desktop Action boost]
Name=🚀 Турбо
Exec=$BIN/fanprofile-gui boost

[Desktop Action max]
Name=🔥 Максимум
Exec=$BIN/fanprofile-gui max

[Desktop Action max10]
Name=⏱ Максимум на 10 минут
Exec=$BIN/fanprofile-gui max 10m

[Desktop Action monitor]
Name=📊 Монитор
Exec=$BIN/fanprofile-gui monitor
EOF
chown "$U:" "$APPS/$P.desktop"

if [[ $DESKTOP_ICONS == yes ]]; then
  mkdir -p "$DESK"
  for spec in "quiet|🌙 Тихий" "auto|🌀 Авто" "boost|🚀 Турбо" "max|🔥 Максимум"; do
    id=${spec%%|*}; name=${spec#*|}
    f="$DESK/$P-$id.desktop"
    cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=$P: $name
Comment=$P — включить профиль $name
Exec=$BIN/fanprofile-gui $id
Icon=$ICONS/fan-$id.svg
Terminal=false
EOF
    chmod +x "$f"; chown "$U:" "$f"
    if has_session; then as_user gio set "$f" metadata::trusted true 2>/dev/null || true; fi
  done
fi
as_user update-desktop-database "$APPS" 2>/dev/null || true

TRAY_OK="нет"
if [[ $TRAY == yes ]]; then
  cat > "$AUTOSTART/$P-tray.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$P — значок в панели
Exec=$BIN/fanprofile-tray
Icon=$ICONS/fan-auto.svg
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=3
NoDisplay=true
EOF
  chown "$U:" "$AUTOSTART/$P-tray.desktop"
  if has_session; then
    as_user gnome-extensions enable ubuntu-appindicators@ubuntu.com 2>/dev/null || true
    if as_user systemd-run --user --quiet --collect --unit="$P-tray" "$BIN/fanprofile-tray" 2>/dev/null; then
      TRAY_OK="запущен"
    else
      TRAY_OK="появится после следующего входа"
    fi
  else
    TRAY_OK="появится после следующего входа"
  fi
fi

HK="нет"
if [[ $HOTKEYS == yes ]]; then
  hotkeys add; HK="Super+Alt+1..4 — профили, Super+Alt+0 — статус"
else
  hotkeys remove
fi

echo
echo -e "\e[1;32m  ✔ $P v$VERSION установлен\e[0m"
echo
echo "  Профиль сейчас:   $(fanprofile status)"
echo "  Значок в панели:  $TRAY_OK"
echo "  Горячие клавиши:  $HK"
echo
echo "  fanprofile quiet | auto | boost | max     включить профиль"
echo "  fanprofile max 10m                        Максимум на 10 минут"
echo "  fanprofile watch                          монитор в реальном времени"
echo "  fanprofile doctor                         проверка"
echo
echo "  Первый запуск новых вентиляторов — калибровка 1–3 мин, обороты будут скакать."

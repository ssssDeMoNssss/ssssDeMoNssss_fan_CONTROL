#!/usr/bin/env bash
# Полный конфиг fan2go для ASUS Crosshair VIII + 2x RTX 3070 Ti
# Профили: fanprofile auto | fanprofile max
set -euo pipefail
[[ $EUID -eq 0 ]] || exec sudo bash "$0" "$@"

DIR=/etc/fan2go
[[ -f $DIR/auto.yaml ]] && cp $DIR/auto.yaml $DIR/auto.yaml.bak.$(date +%s)

cat > $DIR/auto.yaml <<'EOF'
dbPath: "/etc/fan2go/fan2go.db"

sensors:
  - id: cpu_temp
    hwmon:
      platform: k10temp
      index: 1                     # Tctl
  - id: gpu0_temp
    nvidia:
      device: nvidia-10DE2482-0B00
      index: 1
  - id: gpu1_temp
    nvidia:
      device: nvidia-10DE2482-0C00
      index: 1

curves:
  - id: cpu_curve                  # CPU: 45 °C — минимум, 80 °C — 100%
    linear:
      sensor: cpu_temp
      min: 45
      max: 80
  - id: gpu0_curve                 # GPU: 50 °C — минимум, 80 °C — 100%
    linear:
      sensor: gpu0_temp
      min: 50
      max: 80
  - id: gpu1_curve
    linear:
      sensor: gpu1_temp
      min: 50
      max: 80
  - id: case_curve                 # корпус: самый горячий из CPU и обеих GPU
    function:
      type: maximum
      curves:
        - cpu_curve
        - gpu0_curve
        - gpu1_curve
  - id: max_curve                  # всегда 100%
    linear:
      sensor: cpu_temp
      min: 0
      max: 1

fans:
  # --- материнская плата (nct6798) ---
  - id: cpu_fan                    # канал 2 — CPU_FAN
    hwmon: { platform: nct6798, rpmChannel: 2 }
    neverStop: true
    curve: cpu_curve
  - id: mb_fan1
    hwmon: { platform: nct6798, rpmChannel: 1 }
    neverStop: true
    curve: case_curve
  - id: mb_fan3
    hwmon: { platform: nct6798, rpmChannel: 3 }
    neverStop: true
    curve: case_curve
  - id: mb_fan4
    hwmon: { platform: nct6798, rpmChannel: 4 }
    neverStop: true
    curve: case_curve
  - id: mb_fan5
    hwmon: { platform: nct6798, rpmChannel: 5 }
    neverStop: true
    curve: case_curve
  # Канал 6 (0 RPM) — пусто. Канал 7 (~2700 RPM) — похоже на помпу,
  # оставлен под управлением BIOS: его не трогаем.

  # --- видеокарты ---
  - id: gpu0_fan
    nvidia: { device: nvidia-10DE2482-0B00, index: 1 }
    curve: gpu0_curve
  - id: gpu1_fan
    nvidia: { device: nvidia-10DE2482-0C00, index: 1 }
    curve: gpu1_curve
EOF

# fanprofile: в режиме max все вентиляторы переводятся на max_curve
cat > /usr/local/bin/fanprofile <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
DIR=/etc/fan2go
case "${1:-status}" in
  auto) sudo cp $DIR/auto.yaml $DIR/active.yaml ;;
  max)  sed -E 's/^(\s*curve:).*/\1 max_curve/' $DIR/auto.yaml | sudo tee $DIR/active.yaml >/dev/null ;;
  status)
    if grep -qE '^\s*curve: max_curve' $DIR/active.yaml 2>/dev/null; then echo max; else echo auto; fi
    exit 0 ;;
  *) echo "Использование: fanprofile auto|max|status"; exit 1 ;;
esac
sudo fan2go -c $DIR/active.yaml config validate
sudo systemctl restart fan2go
echo "Профиль: $1"
EOF
chmod 755 /usr/local/bin/fanprofile

ln -sf $DIR/active.yaml $DIR/fan2go.yaml
fanprofile auto
echo "Новые вентиляторы сейчас откалибруются (1–3 минуты). Лог: journalctl -u fan2go -f"

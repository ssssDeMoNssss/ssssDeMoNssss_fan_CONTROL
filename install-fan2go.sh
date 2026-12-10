#!/usr/bin/env bash
# Установка fan2go (альтернатива CoolerControl) на Ubuntu 26
# Плата: ASUS Crosshair VIII (Nuvoton NCT6798D + AMD Ryzen / k10temp)
set -euo pipefail

[[ $EUID -eq 0 ]] || exec sudo bash "$0" "$@"

echo "==> Пакеты: lm-sensors, curl"
apt update
apt install -y lm-sensors curl

echo "==> Драйвер датчиков материнской платы (nct6775)"
modprobe nct6775 || echo "!! nct6775 не загрузился — см. примечание в конце"
echo nct6775 > /etc/modules-load.d/nct6775.conf
sensors-detect --auto >/dev/null || true

echo "==> Останавливаю CoolerControl, чтобы не было конфликта"
systemctl disable --now coolercontrold 2>/dev/null || true
systemctl disable --now coolercontrol-liqctld 2>/dev/null || true

echo "==> Скачиваю fan2go"
curl -fL -o /tmp/fan2go \
  https://github.com/markusressel/fan2go/releases/latest/download/fan2go-linux-amd64
install -m 755 /tmp/fan2go /usr/local/bin/fan2go

echo "==> Шаблон конфига"
mkdir -p /etc/fan2go
if [[ ! -f /etc/fan2go/fan2go.yaml ]]; then
cat > /etc/fan2go/fan2go.yaml <<'EOF'
dbPath: "/etc/fan2go/fan2go.db"

sensors:
  - id: cpu_temp
    hwmon:
      platform: k10temp   # температура Ryzen (Tctl)
      index: 1

curves:
  - id: cpu_curve
    linear:
      sensor: cpu_temp
      min: 40             # °C — минимальные обороты
      max: 80             # °C — максимальные обороты

fans:
  # Каналы поправь по выводу `fan2go detect`
  - id: cpu_fan
    hwmon:
      platform: nct6798
      rpmChannel: 2
    neverStop: true
    curve: cpu_curve
EOF
fi

echo "==> systemd-сервис"
cat > /etc/systemd/system/fan2go.service <<'EOF'
[Unit]
Description=fan2go fan control
After=lm-sensors.service

[Service]
ExecStart=/usr/local/bin/fan2go -c /etc/fan2go/fan2go.yaml --no-style
Restart=always
RestartSec=1s

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload

cat <<'EOF'

Готово. Дальше:
  1) sudo fan2go detect                 — посмотреть платформы и каналы
  2) sudo nano /etc/fan2go/fan2go.yaml  — вписать свои вентиляторы/каналы
  3) sudo fan2go config validate        — проверить конфиг
  4) sudo systemctl enable --now fan2go — запустить
  Логи: journalctl -u fan2go -f

Если в `sensors` нет nct6798: добавь в GRUB_CMDLINE_LINUX_DEFAULT
параметр acpi_enforce_resources=lax, затем sudo update-grub и перезагрузка.
EOF

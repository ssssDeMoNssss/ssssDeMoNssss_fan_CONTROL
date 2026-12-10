#!/usr/bin/env bash
# Профили для fan2go: auto (кривая по температуре) и max (всё на 100%)
# Переключение: fanprofile auto | fanprofile max | fanprofile status
set -euo pipefail
[[ $EUID -eq 0 ]] || exec sudo bash "$0" "$@"

DIR=/etc/fan2go

# 1. Текущий конфиг становится профилем auto
if [[ -f $DIR/fan2go.yaml && ! -f $DIR/auto.yaml ]]; then
  mv $DIR/fan2go.yaml $DIR/auto.yaml
fi
[[ -f $DIR/auto.yaml ]] || { echo "Нет $DIR/auto.yaml"; exit 1; }

# 2. Добавляю кривую max_curve: при любой температуре выше 1°C — 100%
if ! grep -q 'id: max_curve' $DIR/auto.yaml; then
  sed -i '/^curves:/a\  - id: max_curve\n    linear:\n      sensor: cpu_temp\n      min: 0\n      max: 1' $DIR/auto.yaml
fi

# 3. Команда переключения
cat > /usr/local/bin/fanprofile <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
DIR=/etc/fan2go
case "${1:-status}" in
  auto)
    sudo cp $DIR/auto.yaml $DIR/active.yaml ;;
  max)
    # все вентиляторы с cpu_curve переводятся на max_curve
    sed 's/curve: cpu_curve/curve: max_curve/' $DIR/auto.yaml | sudo tee $DIR/active.yaml >/dev/null ;;
  status)
    if grep -q 'curve: max_curve' $DIR/active.yaml 2>/dev/null; then echo max; else echo auto; fi
    exit 0 ;;
  *) echo "Использование: fanprofile auto|max|status"; exit 1 ;;
esac
sudo fan2go -c $DIR/active.yaml config validate
sudo systemctl restart fan2go
echo "Профиль: $1"
EOF
chmod 755 /usr/local/bin/fanprofile

# 4. Сервис читает active.yaml
sed -i "s#^ExecStart=.*#ExecStart=/usr/local/bin/fan2go -c $DIR/active.yaml --no-style#" \
  /etc/systemd/system/fan2go.service
systemctl daemon-reload

cp $DIR/auto.yaml $DIR/active.yaml
systemctl enable fan2go >/dev/null 2>&1

cat <<'EOF'
Готово.
  fanprofile auto    — кривая по температуре CPU (40–80 °C)
  fanprofile max     — все вентиляторы на 100%
  fanprofile status  — какой профиль сейчас
Новые вентиляторы добавляй в /etc/fan2go/auto.yaml с "curve: cpu_curve",
потом снова выполни fanprofile auto (или max).
EOF

#!/bin/sh

# Основные пути
BASE_DIR="/data/torrserver"
MAIN_SCRIPT="$BASE_DIR/startup_torrserver.sh"
SERVICE_SCRIPT="$BASE_DIR/service-torrserv/torrserver"

# 0. Определение пути к подключенной флешке
detect_disk() {
    DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
    if [ -z "$DISK_PATH" ]; then
        echo "[ОШИБКА] Флешка (/mnt/usb-*) не найдена в системе."
        echo "Убедитесь, что накопитель подключен."
        exit 1
    fi
    echo "$DISK_PATH"
}

# 1. Скачивание бинарного файла Torrserver
download_binary() {
    local target_dir="$1"
    
    echo "Скачивание TorrServer Matrix (ARM64)..."
    curl -sLk -o "$target_dir/torrmatrix" "https://github.com/YouROK/TorrServer/releases/latest/download/TorrServer-linux-arm64"
    
    if [ ! -s "$target_dir/torrmatrix" ]; then
        echo "[ОШИБКА] Не удалось скачать файл. Проверьте подключение к интернету."
        exit 1
    fi
    
    chmod +x "$target_dir/torrmatrix"
    echo "Файл успешно сохранен: $target_dir/torrmatrix"
}

# 1.1 Скачивание ffprobe и создание обертки avprobe
download_probes() {
    local target_dir="$1"
    local config_dir="$target_dir/config"
    
    echo "Скачивание ffprobe (ARM64)..."
    curl -sLk -o "$config_dir/ffprobe" "https://github.com/shaka-project/static-ffmpeg-binaries/releases/latest/download/ffprobe-linux-arm64"
    
    if [ -s "$config_dir/ffprobe" ]; then
        chmod +x "$config_dir/ffprobe"
        echo "Файл ffprobe успешно сохранен: $config_dir/ffprobe"
    else
        echo "[ПРЕДУПРЕЖДЕНИЕ] Не удалось скачать ffprobe. Проверьте подключение."
    fi

    if [ ! -f "$config_dir/avprobe" ]; then
        echo "Создание обертки avprobe..."
        # Исправлено: Динамическое определение пути внутри самого скрипта обертки
        cat << 'EOF' > "$config_dir/avprobe"
#!/bin/sh
SCRIPT_DIR="$(dirname "$0")"
exec "$SCRIPT_DIR/ffprobe" "$@"
EOF
        chmod +x "$config_dir/avprobe"
        echo "Файл avprobe успешно создан: $config_dir/avprobe"
    fi
}

# 2. Автозапуск
start_server() {
    (
        sleep 15
        DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
        
        if [ -n "$DISK_PATH" ] && [ -f "$SERVICE_SCRIPT" ]; then
            cp -f "$SERVICE_SCRIPT" /etc/init.d/torrserver
            chmod +x /etc/init.d/torrserver
            /etc/init.d/torrserver start
        fi
    ) &
}

# 3. Установка
install_server() {
    echo "=== Запуск установки TorrServer ==="
    DISK_PATH=$(detect_disk)
    echo "Обнаружен накопитель: $DISK_PATH"
    
    mkdir -p "$BASE_DIR/service-torrserv"
    mkdir -p "$DISK_PATH/torrserver/config"
    mkdir -p "$DISK_PATH/torrserver/log"
    mkdir -p "$DISK_PATH/torrserver/torrents"
    touch "$DISK_PATH/torrserver/log/torrserver.log"
    
    download_binary "$DISK_PATH/torrserver"
    download_probes "$DISK_PATH/torrserver"
    
    echo "Создание файла службы..."
    cat << 'EOF' > "$SERVICE_SCRIPT"
#!/bin/sh /etc/rc.common

START=99
STOP=10

start() {
    DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
    if [ -z "$DISK_PATH" ]; then
        echo "Ошибка: Накопитель не найден."
        return 1
    fi
    BASE_PATH="$DISK_PATH/torrserver"

    if pgrep -f "torrmatrix" > /dev/null; then
        echo "TorrServer уже работает."
    else
        echo "Запуск TorrServer Matrix..."
        export PATH=$PATH:$BASE_PATH/config/
        "$BASE_PATH/torrmatrix" \
            --dontkill \
            --port 8090 \
            --path "$BASE_PATH/config" \
            --logpath "$BASE_PATH/log/torrserver.log" \
            --torrentsdir "$BASE_PATH/torrents" >/dev/null 2>&1 &
    fi
}

stop() {
    echo "Остановка TorrServer Matrix..."
    # Исправлено: Сначала мягкое завершение, затем жесткое, если процесс завис
    for pid in $(pgrep -f "torrmatrix"); do
        kill "$pid" 2>/dev/null
        sleep 1
        kill -9 "$pid" 2>/dev/null
    done
}

status() {
    if pgrep -f "torrmatrix" > /dev/null; then
        echo "TorrServer активен."
    else
        echo "TorrServer остановлен."
    fi
}
EOF
    chmod +x "$SERVICE_SCRIPT"
    
    if [ "$(readlink -f "$0" 2>/dev/null || echo "$0")" != "$MAIN_SCRIPT" ]; then
        echo "Копирование установочного скрипта в $MAIN_SCRIPT..."
        cp -f "$0" "$MAIN_SCRIPT"
        chmod +x "$MAIN_SCRIPT"
    fi
    
    echo "Настройка триггера автозапуска (Firewall)..."
    uci -q delete firewall.startup_torrserver
    uci set firewall.startup_torrserver=include
    uci set firewall.startup_torrserver.type='script'
    uci set firewall.startup_torrserver.path="$MAIN_SCRIPT"
    uci set firewall.startup_torrserver.enabled='1'
    uci commit firewall
    
    cp -f "$SERVICE_SCRIPT" /etc/init.d/torrserver
    chmod +x /etc/init.d/torrserver

    echo "Запускаем TorrServer Matrix..."
    /etc/init.d/torrserver start
    
    LAN_IP=$(uci get network.lan.ipaddr 2>/dev/null || echo "IP_РОУТЕРА")
    echo "=== Установка завершена! ==="
    echo "Служба запущена. Интерфейс: http://$LAN_IP:8090/"
}

# 4. Удаление
uninstall_server() {
    echo "=== Удаление TorrServer ==="
    
    if [ -f /etc/init.d/torrserver ]; then
        /etc/init.d/torrserver stop
        rm -f /etc/init.d/torrserver
    else
        for pid in $(pgrep -f "torrmatrix"); do
            kill -9 "$pid" 2>/dev/null
        done
    fi
    
    # Исправлено: Не используем detect_disk, чтобы скрипт не падал, если флешки нет
    DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
    if [ -n "$DISK_PATH" ] && [ -d "$DISK_PATH/torrserver" ]; then
        echo "Удаление файлов с накопителя ($DISK_PATH/torrserver)..."
        rm -rf "$DISK_PATH/torrserver"
    else
        echo "[ИНФО] Накопитель не найден или папка torrserver отсутствует на флешке."
    fi
    
    echo "Удаление системных файлов ($BASE_DIR)..."
    rm -rf "$BASE_DIR"
    
    if [ -f /etc/config/firewall ]; then
        echo "Очистка триггера автозапуска (Firewall)..."
        uci -q delete firewall.startup_torrserver
        uci commit firewall
    fi
    
    echo "=== Удаление успешно завершено! ==="
}

# 5. Обновление
update_server() {
    echo "=== Обновление TorrServer ==="
    DISK_PATH=$(detect_disk)
    
    echo "Остановка службы..."
    if [ -f /etc/init.d/torrserver ]; then
        /etc/init.d/torrserver stop
    else
        for pid in $(pgrep -f "torrmatrix"); do
            kill "$pid" 2>/dev/null
        done
    fi
    sleep 2
    
    download_binary "$DISK_PATH/torrserver"
    download_probes "$DISK_PATH/torrserver"
    
    echo "Перезапуск службы..."
    if [ -f /etc/init.d/torrserver ]; then
        /etc/init.d/torrserver start
    else
        start_server
    fi
    echo "=== Обновление завершено! ==="
}

# Обработка аргументов
case "$1" in
    install)
        install_server
        ;;
    uninstall)
        uninstall_server
        ;;
    update)
        update_server
        ;;
    "")
        start_server
        ;;
    *)
        echo "Использование: $0 {install|uninstall|update}"
        exit 1
        ;;
esac

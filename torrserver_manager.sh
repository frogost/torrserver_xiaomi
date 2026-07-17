#!/bin/sh

# Основные пути
BASE_DIR="/data/torrserver"
MAIN_SCRIPT="$BASE_DIR/startup_torrserver.sh"
SERVICE_SCRIPT="$BASE_DIR/service-torrserv/torrserver"

# 0. Определение пути к подключенной флешке (оптимизировано)
detect_disk() {
    DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
    if [ -z "$DISK_PATH" ]; then
        echo "[ОШИБКА] Флешка (/mnt/usb-*) не найдена в системе."
        echo "Убедитесь, что накопитель подключен."
        exit 1
    fi
    echo "$DISK_PATH"
}

# 1. Скачивание бинарного файла через curl (для стока Xiaomi)
download_binary() {
    local target_dir="$1"
    echo "Скачивание TorrServer Matrix (ARM64)..."
    
    # Используем curl с флагами: -s (silent), -L (follow location), -k (insecure), -o (output)
    curl -sLk -o "$target_dir/torrmatrix" "https://github.com/YouROK/TorrServer/releases/latest/download/TorrServer-linux-arm64"
    
    if [ ! -s "$target_dir/torrmatrix" ]; then
        echo "[ОШИБКА] Не удалось скачать файл. Проверьте подключение к интернету."
        exit 1
    fi
    
    chmod +x "$target_dir/torrmatrix"
    echo "Файл успешно сохранен: $target_dir/torrmatrix"
}

# 2. Действие без аргументов: Автозапуск (Background)
start_server() {
    # Запуск процесса в фоне для немедленного возврата управления Firewall
    (
        # Ожидание инициализации и монтирования USB-накопителей при старте роутера
        sleep 15
        
        # Проверяем, смонтировалась ли флешка
        DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
        
        if [ -n "$DISK_PATH" ] && [ -f "$SERVICE_SCRIPT" ]; then
            # Копируем скрипт службы в системную директорию инициализации
            cp -f "$SERVICE_SCRIPT" /etc/init.d/torrserver
            chmod +x /etc/init.d/torrserver
            
            # Запускаем службу
            /etc/init.d/torrserver start
        fi
    ) &
}

# 3. Действие: install
install_server() {
    echo "=== Запуск установки TorrServer ==="
    DISK_PATH=$(detect_disk)
    echo "Обнаружен накопитель: $DISK_PATH"
    
    # Создание директорий
    mkdir -p "$BASE_DIR/service-torrserv"
    mkdir -p "$DISK_PATH/torrserver/config"
    
    # Скачивание
    download_binary "$DISK_PATH/torrserver"
    
    # Генерация службы, которая затем будет копироваться в /etc/init.d/
    echo "Создание файла службы..."
    cat << EOF > "$SERVICE_SCRIPT"
#!/bin/sh

export TSD_PATH="$DISK_PATH/torrserver/config"
export HOME="$DISK_PATH/torrserver/config"

case "\$1" in
    start)
        if pgrep -f "torrmatrix" > /dev/null; then
            echo "TorrServer уже работает."
        else
            echo "Запуск TorrServer Matrix..."
            "$DISK_PATH/torrserver/torrmatrix" > /tmp/torrserver.log 2>&1 &
        fi
        ;;
    stop)
        echo "Остановка TorrServer Matrix..."
        pid=\$(pgrep -f "torrmatrix")
        [ -n "\$pid" ] && kill -SIGKILL \$pid
        ;;
    status)
        if pgrep -f "torrmatrix" > /dev/null; then
            echo "TorrServer активен."
        else
            echo "TorrServer остановлен."
        fi
        ;;
    *)
        echo "Использование: /etc/init.d/torrserver {start|stop|status}"
        exit 1
        ;;
esac
EOF
    chmod +x "$SERVICE_SCRIPT"
    
    # Копирование самого себя (этого скрипта) в рабочую директорию
    if [ "$(readlink -f "$0" 2>/dev/null || echo "$0")" != "$MAIN_SCRIPT" ]; then
        echo "Копирование установочного скрипта в $MAIN_SCRIPT..."
        cp -f "$0" "$MAIN_SCRIPT"
        chmod +x "$MAIN_SCRIPT"
    fi
    
    # Интеграция в Firewall
    echo "Настройка триггера автозапуска (Firewall)..."
    if ! grep -q "startup_torrserver" /etc/config/firewall; then
        cat << 'EOF' >> /etc/config/firewall

config include 'startup_torrserver'
    option type 'script'
    option path '/data/torrserver/startup_torrserver.sh'
    option enabled '1'
EOF
    fi

    # Инициируем запуск (без аргументов = фоновая распаковка в init.d)
    "$MAIN_SCRIPT"
    
    LAN_IP=$(uci get network.lan.ipaddr 2>/dev/null || echo "IP_РОУТЕРА")
    echo "=== Установка завершена! ==="
    echo "Служба запущена. Интерфейс: http://$LAN_IP:8090/"
}

# 4. Действие: uninstall
uninstall_server() {
    echo "=== Удаление TorrServer ==="
    
    # Остановка
    if [ -f /etc/init.d/torrserver ]; then
        /etc/init.d/torrserver stop
        rm -f /etc/init.d/torrserver
    else
        pid=$(pgrep -f "torrmatrix")
        [ -n "$pid" ] && kill -SIGKILL $pid
    fi
    
    # Очистка флешки
    DISK_PATH=$(ls -d /mnt/usb-* 2>/dev/null | head -n 1)
    if [ -n "$DISK_PATH" ] && [ -d "$DISK_PATH/torrserver" ]; then
        echo "Удаление файлов с накопителя ($DISK_PATH/torrserver)..."
        rm -rf "$DISK_PATH/torrserver"
    fi
    
    # Очистка системы
    echo "Удаление системных файлов (/data/torrserver)..."
    rm -rf "$BASE_DIR"
    
    # Очистка Firewall
    if [ -f /etc/config/firewall ]; then
        echo "Очистка правил Firewall..."
        sed -i '/config include '\''startup_torrserver'\''/,/option enabled '\''1'\''/d' /etc/config/firewall
        sed -i '${/^[[:space:]]*$/d}' /etc/config/firewall
    fi
    
    echo "=== Удаление успешно завершено! ==="
}

# 5. Действие: update
update_server() {
    echo "=== Обновление TorrServer ==="
    DISK_PATH=$(detect_disk)
    
    echo "Остановка службы..."
    if [ -f /etc/init.d/torrserver ]; then
        /etc/init.d/torrserver stop
    else
        pid=$(pgrep -f "torrmatrix")
        [ -n "$pid" ] && kill -SIGKILL $pid
    fi
    sleep 2
    
    download_binary "$DISK_PATH/torrserver"
    
    echo "Перезапуск службы..."
    "$MAIN_SCRIPT"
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

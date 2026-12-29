# Универсальный VPN-хост Debian 12/13

[README](../README.md) · [Вся документация](README.md)

`optimize_vps_universal.sh` готовит чистый Debian 12/13 VPS как универсальный хост для любого VPN-сервиса: WireGuard, Xray/VLESS/REALITY, OpenVPN, IPsec и других. Скрипт настраивает только базу: пользователя-оператора, SSH, Fail2Ban, автоматические обновления безопасности, адаптивный сетевой стек, nftables, адаптивный swap для VPS с RAM до 2 GiB, Docker CE по флагу, ядро из Backports, лимит journald и модуль `nft_tproxy`. Сами VPN-протоколы, контейнеры и правила маршрутизации приложений он не ставит. По флагу `--terminal` дополнительно ставится терминальный профиль Noctalia LightGray: Fish + Starship, JetBrainsMono Nerd Font и конфиги kitty/fontconfig/atuin. Руководство для администратора, который запускает скрипт от root на целевой машине.

| Скрипт | Версия | Debian | Права | Лог |
|---|---|---|---|---|
| `optimize_vps_universal.sh` | `2.2.0` (`SCRIPT_VERSION`) | 12 (bookworm), 13 (trixie) | root: через `sudo` от обычного пользователя или root с `--user` | `/var/log/vps_universal_optimization.log` |

> [!WARNING]
> Скрипт обновляет пакеты, создает пользователя и выдает ему sudo без пароля, закрывает вход по SSH для всех остальных учетных записей и для root, переписывает sysctl, `/etc/nftables.conf` и конфигурацию Fail2Ban, включает nftables, создает `/swapfile` на VPS с RAM до 2 GiB (если активного swap еще нет), по флагам ставит Docker или настраивает терминальный профиль. Запускайте его только на целевой машине, не на рабочей станции. Перед запуском сделайте снимок VPS: единого отката нет, порядок ручного отката — в разделе [Повторный запуск и откат](#повторный-запуск-и-откат).

## Содержание

- [Для чего](#для-чего)
- [Требования](#требования)
- [Быстрый старт](#быстрый-старт)
- [Параметры запуска](#параметры-запуска)
- [Что делает скрипт](#что-делает-скрипт)
- [Firewall nftables и профили](#firewall-nftables-и-профили)
- [Файлы, которые пишет скрипт](#файлы-которые-пишет-скрипт)
- [Проверка после запуска](#проверка-после-запуска)
- [Повторный запуск и откат](#повторный-запуск-и-откат)
- [Решение проблем](#решение-проблем)
- [См. также](#см-также)

## Для чего

Скрипт нужен, когда на VPS должен быть минимальный, но безопасный и предсказуемый хост под VPN-сервис, без привязки к конкретному VPN-приложению и без тяжелого стека разработки:

- один пользователь-оператор с ключом SSH, в группе `sudo`, с sudo без пароля;
- SSH только по ключу и только для этого пользователя (`AllowUsers`), порт задается флагом `--ssh-port`;
- Fail2Ban с `backend = systemd`, `python3-systemd` и nftables-действиями `nftables-multiport`/`nftables-allports`, без зависимости от `/var/log/auth.log` и без пакета `iptables`;
- автоматические обновления безопасности через `unattended-upgrades` (`Origins-Pattern` Debian security-origin, без автоперезагрузки);
- сетевой стек, адаптированный к объему RAM: BBR, `fq` или `fq_codel`, буферы 16–32 МиБ вместо фиксированных 64 МиБ, conntrack 32768–131072, loose `rp_filter = 2`;
- firewall только на nftables: input `drop`, loopback, established/related, ICMP/ICMPv6 для PMTU и NDP, SSH и только выбранные порты;
- явные профили `wireguard`, `xray`, `openvpn`, `ipsec`, `docker`, которые задают только порты, ESP и forwarding/NAT, но не устанавливают сам сервис;
- адаптивный swap по умолчанию: `/swapfile` 1 GiB при RAM до 1 GiB, 2 GiB при RAM 1–2 GiB, без swap при RAM больше 2 GiB; создается, только если активного swap нет и `/swapfile` еще не существует; `--swap-size-gb N` задает размер явно, `--skip-swap` и `--no-swap` отключают создание; `vm.swappiness = 10` — страховка от OOM на малых VPS;
- vanilla Docker CE только с `--docker`, без `/etc/docker/daemon.json` и systemd override;
- ядро из Debian Backports только по `--kernel-backports` на Debian 12, без сторонних ядер и патчей BBR;
- локали `en_US.UTF-8` и `ru_RU.UTF-8` для SSH-клиентов с сохранением системного языка;
- синхронизация времени через уже установленный NTP-сервис или `systemd-timesyncd`;
- опциональный терминальный профиль Noctalia LightGray (`--terminal`): Fish + Starship, JetBrainsMono Nerd Font и конфиги kitty/fontconfig/atuin для root и оператора.

Чего скрипт намеренно не делает: не ставит WireGuard, Xray, OpenVPN, IPsec, Docker-контейнеры и правила маршрутизации; не настраивает TPROXY (только загружает `nft_tproxy` по `--tproxy`); без `--terminal` не ставит Fish, Starship, JetBrainsMono Nerd Font и конфиги терминала; не ставит Go, Node.js/fnm, irqbalance, udev-планировщики, tmpfs-монтирования, CPU governor и служебные скрипты очистки. Для полного VPS с dev-стеком и UFW используйте [`optimize_vps.sh`](README_VPS.md).

## Требования

- Debian 12 или 13 (`ID=debian`, `VERSION_ID` 12 или 13 в `/etc/os-release`). Другие версии и дистрибутивы скрипт отклоняет до изменений.
- Права root: обычный пользователь через `sudo` или root. `--help` и `--version` работают без root и ничего не меняют.
- Целевой пользователь (оператор): `--user <name>` или `SUDO_USER` при запуске через `sudo`; `root` и системные учетные записи без login-shell отклоняются. От root без `sudo` нужен явный `--user`.
- У целевого пользователя должен быть рабочий ключ SSH: `authorized_keys` с ключом (`ssh-*`, `ecdsa-*`, `sk-*`) или флаги `--ssh-public-key`/`--ssh-public-key-file` (формат проверяется `ssh-keygen -l -f`). Без ключа скрипт останавливается до закалки SSH. Для нового пользователя нужен `--create-user` и источник ключей. Путь `authorized_keys` и `.bashrc` с символическими ссылками отклоняется.
- systemd. Проверка выполняется до любых изменений: без systemd смена `--ssh-port` отклоняется сразу; при прежнем порте остальные шаги применяются, но перезапуск служб остается ручным, а правила nftables действуют до перезагрузки: загрузите `/etc/nftables.conf` вручную через `nft -f /etc/nftables.conf` или init-механизм. Там же до изменений отклоняются активный/включенный `ssh.socket` при смене порта и явный `ListenAddress` с другим портом в `sshd_config` или подключенных `Include`-файлах (неявные адреса OpenSSH 10 из `sshd -T` не считаются явным `ListenAddress`).
- `nft` из пакета `nftables`: скрипт проверяет конфигурацию `nft -c -f` до перезапуска SSH и еще раз до записи `/etc/nftables.conf`, затем применяет ее `nft -f`.
- Свободное место на файловой системе `/` для автоматического swap: около 1,25 GiB при RAM до 1 GiB и 2,25 GiB при RAM 1–2 GiB (размер swap + 10% или 256 MiB, минимум 512 MiB). Если места меньше, авто-режим пропускает создание с предупреждением, явный `--swap-size-gb` завершается ошибкой.
- Интернет к `deb.debian.org` и для `--docker` к `download.docker.com`.
- Для `--kernel-backports` на Debian 12 нужна перезагрузка после установки ядра. На Debian 13 шаг пропускается.
- Для `--terminal` нужен доступ к `deb.debian.org` и `github.com` (Starship 1.28.1, архив JetBrainsMono Nerd Font 3.5.1, закрепленные по SHA-256).

## Быстрый старт

Оператор задается один раз в сессии (замените `ops` на свое имя):

```bash
OPERATOR=ops
```

Запуск под root (первый вход на VPS по ключу или через консоль):

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps_universal.sh) --user "$OPERATOR" --yes
```

Запуск через `sudo` от самого оператора (целевой пользователь — `SUDO_USER`, `--user` не нужен):

```bash
sudo ./optimize_vps_universal.sh --yes
```

Если пользователя еще нет, его можно создать сразу, передав ключ:

```bash
sudo ./optimize_vps_universal.sh --user "$OPERATOR" --create-user \
  --ssh-public-key 'ssh-ed25519 AAAA... your-key' --yes

sudo ./optimize_vps_universal.sh --user "$OPERATOR" --create-user \
  --ssh-public-key-file "/root/$OPERATOR.pub" --yes
```

Базовый хост только с SSH (без профилей) — вариант по умолчанию:

```bash
sudo ./optimize_vps_universal.sh --yes
```

Хост под WireGuard (порт 51820/udp, forwarding и NAT для туннеля):

```bash
sudo ./optimize_vps_universal.sh --profile wireguard --yes
```

Хост под Xray (только 443/tcp, без TPROXY и forwarding по умолчанию):

```bash
sudo ./optimize_vps_universal.sh --profile xray --yes
```

Свои порты и флаги:

```bash
# Добавить TCP/UDP порт (можно несколько раз)
sudo ./optimize_vps_universal.sh --allow tcp:8080 --allow udp:51820 --yes

# OpenVPN: 1194/udp + forwarding/NAT
sudo ./optimize_vps_universal.sh --profile openvpn --yes

# IPsec: 500/udp, 4500/udp и ESP
sudo ./optimize_vps_universal.sh --profile ipsec --yes

# Docker CE (vanilla) и forwarding для контейнеров
sudo ./optimize_vps_universal.sh --docker --yes

# Swap явно 2 GiB (по умолчанию создается только на VPS с RAM до 2 GiB)
sudo ./optimize_vps_universal.sh --swap-size-gb 2 --yes

# Не создавать swap даже на малом VPS
sudo ./optimize_vps_universal.sh --skip-swap --yes

# Ядро из Debian Backports на Debian 12
sudo ./optimize_vps_universal.sh --kernel-backports --yes

# Очередь fq_codel для BBR (для forwarder/gaming)
sudo ./optimize_vps_universal.sh --qdisc fq_codel --yes

# Явный IPv4 forwarding/NAT и IPv6 forwarding
sudo ./optimize_vps_universal.sh --forward --forward-ipv6 --yes

# Модуль nft_tproxy для ручной настройки TPROXY
sudo ./optimize_vps_universal.sh --profile xray --tproxy --yes

# Лимит systemd journal 500M
sudo ./optimize_vps_universal.sh --journald-limit --yes

# Терминальный профиль Noctalia LightGray (Fish, Starship, Nerd Font, конфиги kitty/fontconfig/atuin)
sudo ./optimize_vps_universal.sh --terminal --yes
```

Закрепленный выпуск вместо `main` (теги `vГГГГ.ММ.ДД`, см. [Версии и выпуски](../README.md#версии-и-выпуски)):

```bash
TAG=v2026.12.29   # последний выпуск: https://github.com/snaplyze/optimize-debian/releases/latest
bash <(curl -fsSL "https://raw.githubusercontent.com/snaplyze/optimize-debian/$TAG/optimize_vps_universal.sh") --user "$OPERATOR" --yes
```

Справка и версия без root:

```bash
./optimize_vps_universal.sh --help
./optimize_vps_universal.sh --version
```

Без `--yes` скрипт показывает выбранные параметры (пользователь, профили, порты, forwarding, qdisc, swap, Docker, Backports, journald, TPROXY, терминальный профиль, SSH-порт) и спрашивает `Proceed? [y/N]`.

## Параметры запуска

| Флаг | Значение | Умолчание | Что делает |
|---|---|---|---|
| `--user <name>` | имя пользователя | `SUDO_USER` | Целевой оператор. `root` отклоняется: при `PermitRootLogin no` он остался бы без входа. |
| `--create-user` | — | выключено | Создать пользователя, если его нет (`adduser --disabled-password`, домашний каталог, `authorized_keys`). Без флага отсутствующий пользователь — ошибка. |
| `--ssh-public-key <key>` | строка ключа | пусто | Добавить ключ в `authorized_keys` без дублей; формат проверяется `ssh-keygen -l -f`, имеет приоритет над файлом и `SUDO_USER`. |
| `--ssh-public-key-file <path>` | путь к файлу | пусто | Добавить все непустые строки файла без дублей. Файл проверяется при разборе аргументов. |
| `--ssh-port <port>` | 1–65535 без ведущих нулей | `22` | Порт SSH в drop-in sshd, Fail2Ban и nftables. |
| `--allow tcp:<port>` | 1–65535 | — | Открыть дополнительный TCP-порт в nftables (можно несколько раз, дубли не добавляются). |
| `--allow udp:<port>` | 1–65535 | — | Открыть дополнительный UDP-порт (можно несколько раз). |
| `--profile <name>` | `wireguard`, `xray`, `openvpn`, `ipsec`, `docker` | — | Пресет портов, ESP и forwarding/NAT. Можно несколько раз; сам VPN-сервис не устанавливается. |
| `--forward` | — | выключено | Включить IPv4 forwarding, цепочки forward/masquerade и conntrack timeouts. |
| `--forward-ipv6` | — | выключено | Включить `net.ipv6.conf.all.forwarding = 1` (только по явному флагу). |
| `--tproxy` | — | выключено | Добавить `nft_tproxy` в `modules-load.d` и загрузить модуль; правила TPROXY не создаются. |
| `--qdisc <fq\|fq_codel>` | `fq` или `fq_codel` | `fq` | Значение `net.core.default_qdisc` для BBR. |
| `--kernel-backports` | — | выключено | На Debian 12 подключить `bookworm-backports` и поставить `linux-image-<arch>` и `linux-headers-<arch>`; на Debian 13 пропускается. |
| `--swap-size-gb <N>` | целое 1–1024 | авто | Создать `/swapfile` размером N GiB и строку в `/etc/fstab`, если активного swap еще нет; переопределяет авто-политику. При нехватке места — ошибка. |
| `--skip-swap` | — | выключено | Не создавать swap; отменяет авто-политику и явный `--swap-size-gb` (синоним `--no-swap`). |
| `--no-swap` | — | выключено | То же, что `--skip-swap`: полностью отключить создание swap. |
| `--docker` | — | выключено | Поставить vanilla Docker CE из официального репозитория с закрепленным ключом и добавить оператора в группу `docker`; включает forwarding. |
| `--journald-limit` | — | выключено | Ограничить systemd journal 500M (`SystemMaxUse=500M`, `SystemMaxFileSize=100M`, `RuntimeMaxUse=100M`) и перезапустить `systemd-journald`. |
| `--terminal` | — | выключено | Установить Fish + Starship, JetBrainsMono Nerd Font 3.5.1 и доступные утилиты, записать терминальный профиль Noctalia LightGray (Starship, kitty, fontconfig, atuin, Fish и Bash) для root и оператора. |
| `--yes` | — | выключено | Не задавать вопрос подтверждения и не останавливаться на предупреждении о смене пользователя. |
| `--version` | — | — | Напечатать `optimize_vps_universal.sh 2.2.0` и выйти с кодом 0 без root. |
| `--help`, `-h` | — | — | Показать справку и выйти с кодом 0 без root. |

Неизвестный аргумент — `Unknown argument: ...`, справка в stderr и код 2. Все проверки значений (порты без ведущих нулей, размер swap 1–1024, qdisc, профиль, ключ и файл ключа, `root` как `--user`) выполняются до проверки root и до любых изменений; preflight до мутаций проверяет systemd/смену порта, `ssh.socket` и `ListenAddress`.

### Профили

Профиль задает только набор портов/протоколов и forwarding/NAT; протокол и сервис на хосте вы разворачиваете сами (приложением, контейнером, `apt`, вручную).

| Профиль | Что добавляет | Forwarding/NAT |
|---|---|---|
| `wireguard` | `51820/udp` | да (`ip_forward`, masquerade) |
| `xray` | `443/tcp` | нет (TPROXY только вручную через `--tproxy`) |
| `openvpn` | `1194/udp` | да |
| `ipsec` | `500/udp`, `4500/udp`, протокол ESP | нет (добавьте `--forward`, если нужен транзит) |
| `docker` | нет фиксированных портов | да |

`--docker` устанавливает Docker CE, но профиль `docker` сам Docker не ставит. Профили можно комбинировать: `--profile wireguard --profile xray` откроет `51820/udp` и `443/tcp`.

## Что делает скрипт

Шаги идут в порядке исполнения `optimize_run_steps` (вызывается из `optimize_main` после проверки root). Ошибки обязательных шагов останавливают скрипт с кодом 1.

1. **Разбор аргументов и проверки.** `parse_args`, проверка root, выбор оператора, чтение `/etc/os-release` (только Debian 12/13), проверка существования пользователя и допустимости учетной записи, `preflight_system_checks` (systemd и смена `--ssh-port`, `ssh.socket`, явный `ListenAddress` в `sshd_config` и `Include`-файлах), подтверждение без `--yes`, предупреждение, если текущий пользователь не совпадает с целевым. `--help` и `--version` выходят до проверки root.
2. **Обновление системы и базовые пакеты.** `apt-get update`, `apt-get upgrade -y`, затем `ca-certificates curl sudo gnupg lsb-release iproute2 nftables fail2ban python3-systemd unattended-upgrades`; после установки все пакеты проверяются по статусу `install ok installed`, отсутствие любого — ошибка. UFW и `iptables-legacy` не ставятся и не используются.
3. **Локали.** Ставит `locales`, включает `en_US.UTF-8 UTF-8` и `ru_RU.UTF-8 UTF-8` в `/etc/locale.gen`, выполняет `locale-gen --keep-existing` и проверяет обе локали через `locale -a`. Системный язык не меняется.
4. **Ядро из Debian Backports** (только `--kernel-backports`, только Debian 12). Пишет `/etc/apt/sources.list.d/debian-backports.sources` (`bookworm-backports`), ставит `linux-image-<arch>` и `linux-headers-<arch>` из Backports и проверяет, что установленные версии действительно из этого release; иначе ошибка. Предупреждает о перезагрузке. На Debian 13 шаг пропускается.
5. **Целевой пользователь.** Существующему создает `~/.ssh` (0700), атомарно добавляет проверенные ключи из `--ssh-public-key`, файла (нужен хотя бы один валидный) или `authorized_keys` пользователя `SUDO_USER` без дублей и без перехода по символическим ссылкам; без источника и без ключей в `authorized_keys` останавливается до закалки SSH. Новый создается через `adduser --gecos "" --disabled-password`, имя проверяется, источник ключей выбирается до создания аккаунта; с `--yes` без ключа ошибка, без `--yes` скрипт просит вставить ключ.
6. **Права и sudoers.** `sudo` и `visudo` обязательны; `usermod -aG sudo`; `/etc/sudoers.d/<имя>` и `/etc/sudoers.d/root` с `ALL=(ALL) NOPASSWD:ALL` через общий `common_safe_write_sudoers`: временный файл с точкой в имени, `chmod 440`, `visudo -cf`, затем атомарный `mv`; при ошибке прежний файл остается, а скрипт останавливается. Если группа `docker` уже есть, оператор добавляется в нее.
7. **Синхронизация времени.** `common_enable_time_sync`: оставляет установленный `chrony`, `ntpsec`, `ntp`, `openntpd` или `systemd-timesyncd`, при отсутствии ставит `systemd-timesyncd`, затем `timedatectl set-ntp true`. Ошибка шага не останавливает скрипт.
8. **Терминальный профиль Noctalia LightGray** (только `--terminal`). Ставит `fish`, `git`, `curl`, `fontconfig`, `fonts-jetbrains-mono`, `xz-utils`, Starship 1.28.1 закрепленным релизом с SHA-256 (пакет Debian не используется), JetBrainsMono Nerd Font 3.5.1 из закрепленного архива с маркером завершения в `/usr/local/share/fonts/JetBrainsMonoNerd` и `fc-cache` и доступные утилиты `zoxide`, `direnv`, `eza`, `git-delta`, `lazygit`, `atuin`, `duf`. Для root и оператора пишется общий терминальный профиль: `~/.config/starship.toml` (статический конфиг с `palette = "noctalia"`, `add_newline = false`), `~/.config/fish/config.fish` (профиль `vps`, `FNM_PATH` и `~/.local/share/fnm` при наличии каталога, интерактивные хуки `starship`, `fzf`, `zoxide`, `atuin`, `direnv`), `~/.config/kitty/kitty.conf`, `~/.config/kitty/themes/noctalia.conf`, `~/.config/fontconfig/fonts.conf`, `~/.config/atuin/config.toml` и `~/.bashrc` с переходом в Fish. Чужие файлы сохраняются в `*.backup.<время>.<суффикс>`, одинаковые не переписываются. Конфиги kitty совместимы с Debian 12 (kitty 0.26.5) и Debian 13 (kitty 0.41.1): ключ `cursor_trail` отсутствует в kitty 0.26.5, а `cursor_trail_color` — в обеих версиях, поэтому оба не используются и запуск `kitty --config` проходит без предупреждений о неизвестных ключах.
9. **Автообновления.** `/etc/apt/apt.conf.d/50unattended-upgrades` из общего шаблона: `Origins-Pattern` с `origin=Debian,codename=${distro_codename}-security,label=Debian-Security`, удаление неиспользуемых ядер/зависимостей, без автоматической перезагрузки. `/etc/apt/apt.conf.d/20auto-upgrades`: ежедневные списки и обновления, `AutocleanInterval 7`. Служба включается, если доступна systemd.
10. **Swap.** Адаптивная политика по умолчанию: 1 GiB при `MemTotal` до 1 GiB, 2 GiB при 1–2 GiB; при RAM больше 2 GiB (или если размер RAM неизвестен) swap не создается. `--swap-size-gb N` (1–1024) задает размер явно и переопределяет политику; `--skip-swap` и `--no-swap` отключают создание. Если активный swap уже есть, он не трогается. Существующий неактивный `/swapfile` пропускается с предупреждением, а каталог или символическая ссылка на месте `/swapfile` отклоняются. Перед созданием проверяется свободное место (`размер + max(10%, 256 MiB)`, не меньше 512 MiB): в авто-режиме при нехватке места шаг пропускается с предупреждением, при явном размере — ошибка. Создание транзакционное: `umask 077` и `fallocate -l NG` (при сбое — `dd`), `chmod 600`, `mkswap`, `swapon`, затем атомарная запись одной строки `/swapfile none swap sw 0 0` в `/etc/fstab`; при сбое `mkswap`, `swapon` или записи fstab созданный файл удаляется, `swapoff` откатывает активацию, прежний fstab сохраняется. `vm.swappiness = 10` задается в sysctl. Swap — страховка от OOM на малых VPS при обновлениях и нагрузке, а не ускоритель.
11. **Docker CE** (только `--docker`). Ключ скачивается заново и принимается только с закрепленным отпечатком `9DC858229FC7DD38854AE2D88D81803C0EBFCD88` в `/etc/apt/keyrings/docker.gpg`; при отказе шаг останавливается, репозиторий не добавляется. Источник deb822 `/etc/apt/sources.list.d/docker.sources`, пакеты `docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin` проверяются по статусу `install ok installed` и бинарнику `docker`, ошибка — остановка. Включаются `docker.service`/`docker.socket`, создается группа `docker`, оператор добавляется в нее. `daemon.json` и systemd override не пишутся. В конце скрипт предупреждает, что Docker публикует порты своими правилами в обход input, и проверяет `docker ps` и `ss -tulpn` (если команды доступны).
12. **Модули и sysctl.** `/etc/modules-load.d/99-vps-universal.conf`: `tcp_bbr`, `tun`, `wireguard`, `nf_conntrack`; с `--tproxy` дополнительно `nft_tproxy`. Модули загружаются через `modprobe` до sysctl. `/etc/sysctl.d/99-vps-universal.conf` применяется `sysctl -e -p`; при ошибке выводится предупреждение и не пишется ложный успех. Значения зависят от `MemTotal`:

    | RAM | `rmem/wmem_default` | `rmem/wmem_max` | `netdev_max_backlog` | `somaxconn` | `nf_conntrack_max` |
    |---|---|---|---|---|---|
    | до 1 GiB включительно | 262144 | 16777216 (16 МиБ) | 5000 | 4096 | 32768 |
    | больше 1 GiB, меньше 4 GiB | 262144 до 2 GiB, 524288 выше | 16777216 (16 МиБ) | 8192 | 4096 до 2 GiB, 8192 выше | 65536 |
    | 4 GiB и больше | 524288 | 33554432 (32 МиБ) | 16384 | 8192 | 131072 |

    Постоянно задаются: `net.core.default_qdisc = <qdisc>`, `net.ipv4.tcp_congestion_control = bbr`, `optmem_max = 2097152`, `tcp_rmem`/`tcp_wmem = 4096 <default> <max>`, `udp_rmem_min = udp_wmem_min = 16384`, `tcp_fastopen = 3`, `tcp_slow_start_after_idle = 0`, `tcp_tw_reuse = 1`, `tcp_fin_timeout = 15`, `tcp_mtu_probing = 1`, `tcp_syncookies = 1`, `rp_filter = 2` для `all` и `default`, `accept_source_route = 0`, `accept_redirects = 0`, `send_redirects = 0`, `vm.swappiness = 10`. Байтовых значений в `udp_mem` нет; `vm.overcommit_memory`, `kernel.pid_max` и `vm.min_free_kbytes` не задаются. `ip_forward = 1` появляется при IPv4 forwarding (профиль с forwarding или `--forward`); timeouts conntrack (`udp_timeout = 60`, `udp_timeout_stream = 120`, `tcp_timeout_established = 1800`) — при любом forwarding, включая `--forward-ipv6`; `net.ipv6.conf.all.forwarding = 1` — только с `--forward-ipv6`. GRO/GSO/TSO и очереди NIC скрипт не отключает и не перенастраивает.
13. **Fail2Ban.** `/etc/fail2ban/jail.local`: `[DEFAULT]` `bantime = 3600`, `findtime = 600`, `maxretry = 5`, `backend = systemd`, `banaction = nftables-multiport`, `banaction_allports = nftables-allports`; `[sshd]` `enabled = true`, `port = <ssh-port>`, `maxretry = 3`, `bantime = 7200`. Если файл уже совпадает, он не перезаписывается; отличающийся сохраняется в `jail.local.backup.<дата_время>`. Служба включается и перезапускается, ошибки перезапуска не скрываются.
14. **Лимит journald** (только `--journald-limit`). `/etc/systemd/journald.conf.d/00-journal-size.conf` с `SystemMaxUse=500M`, `SystemMaxFileSize=100M`, `RuntimeMaxUse=100M`; перезапуск `systemd-journald`.
15. **Закалка SSH.** Пишется `/etc/ssh/sshd_config.d/00-vps-universal-hardening.conf`: `PermitRootLogin no`, `PasswordAuthentication no`, `PubkeyAuthentication yes`, `PermitEmptyPasswords no`, `KbdInteractiveAuthentication no`, `ChallengeResponseAuthentication no`, `X11Forwarding no`, `ClientAliveInterval 300`, `ClientAliveCountMax 2`, `MaxAuthTries 3`, `AllowUsers <пользователь>`, `Port <ssh-port>`. Прежний drop-in этого пути сохраняется во временный файл; прежние drop-in наших старых версий (только если они распознаны по заголовку или содержимому) временно сохраняются и удаляются. Затем `sshd -t`, сверка действующих значений через `sshd -T` (`common_sshd_effective_mismatches`) и перезапуск `ssh.service` (запасной `sshd.service`). При ошибке `sshd -t` или расхождении `sshd -T` прежние drop-in возвращаются, SSH не перезапускается; при ошибке перезапуска прежние drop-in возвращаются и SSH перезапускается со старой конфигурацией. После успешного перезапуска через `ss -ltn` проверяется фактическое прослушивание порта; без него drop-in откатывается и SSH перезапускается. Без systemd смена порта отклоняется в preflight до мутаций, а при том же порте drop-in пишется с предупреждением перезапустить SSH вручную. Перед закалкой `validate_firewall_candidate` проверяет конфиг nftables; если шаг nftables затем падает, drop-in SSH откатывается и SSH перезапускается.
16. **nftables.** См. [Firewall nftables и профили](#firewall-nftables-и-профили). До шага SSH синтаксис кандидата уже проверен `nft -c -f`, а при ошибке применения, `enable`/`start` или проверки состояния службы прежний SSH drop-in откатывается.
17. **Сводка.** Выводит выбранные профили, порты, forwarding, qdisc, swap, Docker, Backports, journald, TPROXY, таблицу nftables; напоминает перелогиниться для Docker и перезагрузиться после `--kernel-backports`.

## Firewall nftables и профили

Скрипт использует только nftables. UFW и `iptables-legacy` не вызываются. Конфигурация пишется в `/etc/nftables.conf` и заменяет только таблицу `inet vps_universal`; таблицы других сервисов (например, Docker) не сбрасываются, потому что `flush ruleset` не используется.

- Проверка: кандидат рендерится во временный файл рядом с `/etc/nftables.conf`, проверяется `nft -c -f`; при ошибке существующий `/etc/nftables.conf` не меняется.
- Применение: прежний файл сохраняется во временный backup, новый атомарно переносится на место, выполняется `nft -f /etc/nftables.conf`. Если применение или служба завершились ошибкой, загруженная таблица `inet vps_universal` снимается, файл восстанавливается из backup и прежняя конфигурация применяется снова; если прежнего файла не было, новый файл удаляется.
- Служба: при systemd `nftables.service` включается, запускается и проверяется через `is-enabled`/`is-active` (для oneshot-юнита Debian — `active (exited)`), в том числе при повторном запуске. Ошибка `enable`/`start`/проверки состояния завершает шаг firewall с кодом 1, не выводит сообщение об успешном применении, возвращает прежнее состояние автозапуска службы и откатывает конфигурацию; без systemd выводится предупреждение, что правила действуют до перезагрузки и загружаются вручную (`nft -f /etc/nftables.conf`).
- Остановка и перезапуск: в Debian `ExecStop` юнита `nftables.service` выполняет `nft flush ruleset`, поэтому не используйте `systemctl stop`, `restart` или `disable --now` для этого юнита на хосте с Docker/Fail2Ban: они сбрасывают таблицы других сервисов. Для применения нового файла запускайте `nft -f /etc/nftables.conf`.
- Цепочка `input`: политика `drop`; принимаются `lo`, `established,related`, `invalid` отбрасывается; ICMP (`ip protocol icmp accept`) и ICMPv6 (`meta l4proto ipv6-icmp accept`) для PMTU и NDP; SSH-порт; все порты из `--allow` и профилей; для IPsec — `meta l4proto esp accept`. Весь UDP никогда не открывается.
- Цепочка `forward` (только при forwarding): политика `accept`, чтобы не ломать NAT приложений; явные `accept` для `wg*`, `tun*`, `tap*`, `docker0`, `br-*` в обе стороны и для established/related.
- Цепочка `postrouting` (только при forwarding): `iifname { "wg*", "tun*", "tap*", "docker0", "br-*" } oifname != "lo" masquerade` — NAT для туннелей и контейнеров. Если вашему приложению нужны другие интерфейсы или правила forward, добавьте их отдельно: скрипт не угадывает имена интерфейсов VPN.
- TPROXY: по умолчанию правил TPROXY нет, Xray открывает только `443/tcp`. `--tproxy` только добавляет и загружает модуль `nft_tproxy`; policy routing, метки и правила TPROXY настраивает само прокси-приложение.
- Docker: `--docker` ставит Docker CE, но его опубликованные порты идут через собственные правила Docker в обход `input`. После запуска контейнеров проверяйте `docker ps` и `ss -tulpn`; при необходимости ограничивайте публикацию портов в compose/`--publish 127.0.0.1:...`.

## Файлы, которые пишет скрипт

«Как откатить» — ручные команды; скрипт сам откатывает SSH drop-in при ошибке шага SSH или шага nftables и восстанавливает `/etc/nftables.conf` при ошибке применения, `enable`/`start` или проверки состояния службы.

| Путь | Что | Как откатить |
|---|---|---|
| `/etc/ssh/sshd_config.d/00-vps-universal-hardening.conf` | закалка SSH; прежние drop-in наших старых версий (по заголовку) удаляются | `rm` файла, `sshd -t`, `systemctl restart ssh`; прежние значения вернутся из `sshd_config` и других drop-in |
| `/etc/sudoers.d/<пользователь>`, `/etc/sudoers.d/root` | `<имя> ALL=(ALL) NOPASSWD:ALL`, `root ALL=(ALL) NOPASSWD:ALL` | `rm` файлов; `gpasswd -d <пользователь> sudo` при необходимости |
| `/home/<пользователь>/.ssh/authorized_keys` | добавленные ключи (0600), без дублей | удалить добавленные строки; созданного пользователя — `deluser --remove-home <имя>` (необратимо) |
| `/etc/locale.gen` | строки `en_US.UTF-8 UTF-8`, `ru_RU.UTF-8 UTF-8` | удалить лишние строки и выполнить `locale-gen` |
| `/etc/sysctl.d/99-vps-universal.conf` | адаптивный sysctl (см. таблицу выше) | `rm`, затем `sysctl --system`; значения в ядре держатся до перезагрузки или `sysctl -w` |
| `/etc/modules-load.d/99-vps-universal.conf` | `tcp_bbr`, `tun`, `wireguard`, `nf_conntrack`; с `--tproxy` еще `nft_tproxy` | `rm`; модули выгрузятся после перезагрузки/вручную |
| `/etc/nftables.conf` | таблица `inet vps_universal`: input drop, выбранные порты, forward/NAT при forwarding | вернуть снимок файла до запуска или удалить таблицу `nft delete table inet vps_universal`; временная копия прежнего файла хранится только до успешного завершения шага firewall; `systemctl disable nftables` при необходимости (не используйте `stop`/`restart`/`disable --now`: `ExecStop` юнита Debian выполняет `nft flush ruleset` и сбрасывает таблицы других сервисов, включая Docker и Fail2Ban) |
| `/etc/fail2ban/jail.local`, `jail.local.backup.*` | джейл `sshd` с `backend = systemd` и nftables-действиями; копия при отличии | вернуть `.backup.*` или удалить, `systemctl restart fail2ban` |
| `/etc/apt/apt.conf.d/50unattended-upgrades`, `20auto-upgrades` | автообновления только безопасности, без автоперезагрузки | удалить файлы или `apt-get purge unattended-upgrades` |
| `/etc/systemd/journald.conf.d/00-journal-size.conf` | лимиты journald (только `--journald-limit`) | удалить, `systemctl restart systemd-journald` |
| `/swapfile`, строка в `/etc/fstab` | swap-файл 1–2 GiB (авто на VPS с RAM до 2 GiB) или N GiB (`--swap-size-gb`) | `swapoff /swapfile`, удалить строку из `/etc/fstab`, `rm /swapfile` |
| `/etc/apt/keyrings/docker.gpg`, `/etc/apt/sources.list.d/docker.sources` | ключ Docker с закрепленным отпечатком, источник deb822 (только `--docker`) | `rm` обоих, `apt-get update`; пакеты — `apt-get purge docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin` |
| `/etc/apt/sources.list.d/debian-backports.sources` | `bookworm-backports` (только `--kernel-backports` на Debian 12) | `rm`, `apt-get update`; установленное ядро остается до удаления пакетов |
| `/var/log/vps_universal_optimization.log` | сообщения скрипта | `rm` |
| `~/.config/starship.toml`, `~/.config/fish/config.fish`, `~/.config/kitty/kitty.conf`, `~/.config/kitty/themes/noctalia.conf`, `~/.config/fontconfig/fonts.conf`, `~/.config/atuin/config.toml`, `~/.bashrc` (root и оператор, только `--terminal`) | терминальный профиль Noctalia LightGray; чужие файлы сохранены в `*.backup.<время>.<суффикс>` | удалить файлы, вернуть копии `*.backup.*`; `apt-get purge fish` |
| `/usr/local/share/fonts/JetBrainsMonoNerd`, пакет `fonts-jetbrains-mono` (только `--terminal`) | JetBrainsMono Nerd Font 3.5.1 и JetBrains Mono | `rm -rf` каталога, `apt-get purge fonts-jetbrains-mono`, `fc-cache -f` |
| `/usr/local/bin/starship` (только `--terminal`) | Starship 1.28.1 | удалить файл |

## Проверка после запуска

Откройте вторую SSH-сессию от имени оператора, не закрывая текущую, и проверьте:

```bash
sudo sshd -t
sudo sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers|port) '
sudo systemctl status ssh fail2ban nftables --no-pager
sudo systemctl is-enabled nftables.service
sudo systemctl is-active nftables.service
sudo fail2ban-client status sshd
sudo nft list table inet vps_universal
sudo nft list ruleset
sysctl net.ipv4.ip_forward net.ipv4.tcp_congestion_control net.core.default_qdisc \
  net.core.rmem_max net.core.netdev_max_backlog net.netfilter.nf_conntrack_max
lsmod | grep -E '^(tcp_bbr|tun|wireguard|nft_tproxy) '
swapon --show
locale -a | grep -Ei '^(en_US|ru_RU)\.utf-?8$'
sudo -n true && echo 'sudo без пароля работает'
cat /etc/apt/apt.conf.d/50unattended-upgrades
# после --terminal:
fish --version && starship --version
fc-list | grep -F 'JetBrainsMono Nerd Font Mono' | head -1
```

Ожидается: `AllowUsers <оператор>`, `PermitRootLogin no`, `PasswordAuthentication no`, порт из `--ssh-port`; `nftables.service` включен (`enabled`) и активен (`active`); в `nft list table inet vps_universal` политика `drop` у input и только SSH и выбранные порты/ESP; `tcp_congestion_control = bbr`, `default_qdisc` из `--qdisc`; `id "$OPERATOR"` показывает `sudo` (и `docker` после `--docker`); `fail2ban-client status sshd` работает с журналом systemd; `swapon --show` показывает `/swapfile` на VPS с RAM до 2 GiB без прежнего swap (или после `--swap-size-gb`), а при RAM больше 2 GiB, `--skip-swap` и `--no-swap` пуст, если другого swap не было. После `--terminal` в `~/.config` есть конфиги Starship, kitty, fontconfig и atuin, а `fc-list` видит `JetBrainsMono Nerd Font Mono`.

После `--kernel-backports` перезагрузитесь и проверьте `uname -r` (на Debian 12 версия содержит `+bpo`). После `--docker` перелогиньтесь перед использованием Docker без sudo и проверьте опубликованные порты (`docker ps`, `ss -tulpn`). Для проверки запрета лишних портов с другой машины: `nmap -Pn -p- <IP>` покажет только SSH и выбранные профилем/`--allow` порты (ICMP отдельно).

## Повторный запуск и откат

Повторный запуск с теми же флагами идемпотентен: конфигурации переписываются тем же содержимым, одинаковые файлы терминального профиля не переписываются, чужие получают копию `*.backup.<время>.<суффикс>` один раз, `authorized_keys` не дублирует ключи, `jail.local` создает backup только при отличии, активный swap не пересоздается, `nftables.conf` перепроверяется и применяется заново, sudoers остается проверенным. Если `sshd -T` показывает расхождение из-за чужого drop-in, который сортируется раньше `00-vps-universal-hardening.conf`, или строки выше `Include` в `/etc/ssh/sshd_config`, скрипт останавливается и возвращает прежний drop-in без перезапуска SSH.

Смена `--ssh-port`: preflight заранее проверяет systemd, `ssh.socket`, явный `ListenAddress` и канонический порт; затем скрипт проверяет синтаксис firewall, перезапускает SSH на новом порту, проверяет прослушивание, применяет nftables с новым портом и при ошибке firewall возвращает прежний SSH drop-in с перезапуском SSH. Держите текущую сессию открытой и проверьте вход по новому порту из второй сессии; старый порт из прежнего `/etc/nftables.conf` заменяется при применении. Если запуск прервался до шага firewall, прежний `nftables.conf` еще открывает старый порт, а sshd уже может слушать новый: не закрывайте текущую сессию и повторите запуск или восстановите доступ через консоль провайдера.

Единого отката нет, кроме автоматического отката drop-in SSH и `/etc/nftables.conf` при ошибке соответствующего шага. Надежный откат — снимок VPS до запуска. Ручной порядок, который не отрезает SSH: сначала вернуть прежний SSH (`rm` нового drop-in, `sshd -t`, `systemctl restart ssh`, проверить вход в новой сессии), затем вернуть `/etc/nftables.conf` и `nft -f /etc/nftables.conf` (или удалить нашу таблицу), остальное — по таблице файлов. Удаленные пакеты и созданного пользователя откатывают вручную.

## Решение проблем

**`Target user is not set`.** Запуск от root без `sudo` и без `--user`. Добавьте `--user "$OPERATOR"` или запускайте через `sudo` от обычного пользователя.

**`root cannot be the target user`.** `--user root` недопустим: с `PermitRootLogin no` сервер остался бы без входа. Укажите обычного пользователя, при необходимости с `--create-user`.

**`User <имя> does not exist`.** Пользователя нет, а `--create-user` не передан.

**`Existing user <имя> has no authorized_keys`** или **`Cannot create <имя> safely`.** Нет источника ключей. Передайте `--ssh-public-key` или `--ssh-public-key-file`, либо заранее положите ключ в `~/.ssh/authorized_keys` пользователя. С `--yes` интерактивного запроса ключа нет.

**Предупреждение `You are logged in as <X>, but SSH hardening allows only <Y>`.** После перезапуска SSH текущая учетная запись потеряет вход. Прервите запуск (`N`) и запустите от нужного пользователя или убедитесь, что у `<Y>` есть рабочий ключ, затем проверьте вход из новой сессии до закрытия текущей.

**`sshd does not take the hardening values (sshd -T)`.** Другой drop-in с именем, которое сортируется раньше `00-vps-universal-hardening.conf`, или строка выше `Include` в `/etc/ssh/sshd_config` задает перечисленные параметры; либо в `/etc/ssh/sshd_config` нет строки `Include /etc/ssh/sshd_config.d/*.conf`, и drop-in не читается. Скрипт уже вернул прежнюю конфигурацию и не перезапускал SSH. Уберите конфликт и повторите запуск.

**`Failed to restart the SSH service`.** Обычно новый порт занят. Скрипт вернул прежние drop-in и перезапустил SSH на старой конфигурации. Выберите другой `--ssh-port`; если SSH не поднялся — смотрите `systemctl status ssh` и `journalctl -u ssh` через консоль провайдера.

**`systemd is not available, so the SSH service cannot be restarted`.** Без systemd смена порта отклоняется. Оставьте текущий порт или перезапустите SSH вручную.

**`nftables configuration check failed`.** `nft -c -f` не принял сгенерированные правила (проверка выполняется до перезапуска SSH и до записи) (обычно старая/несовместимая версия nftables или неожиданный модуль ядра). `/etc/nftables.conf` не изменен. Проверьте вывод `nft --version` и `nft -c -f` на копии файла, обновите пакет `nftables`.

**`Failed to apply the nftables configuration`.** `nft -f` не применил правила; скрипт восстановил прежний `/etc/nftables.conf`, попытался применить его снова и откатил SSH drop-in с перезапуском SSH. Проверьте `nft list ruleset`, `systemctl status nftables`, `dmesg | tail`; если прежняя конфигурация тоже не применяется, загрузите ее через консоль или удалите нашу таблицу `nft delete table inet vps_universal`.

**`Could not enable nftables.service for boot` / `Could not start nftables.service` / `nftables.service is not enabled after enabling it` / `nftables.service is not active after start`.** Служба systemd не включилась, не запустилась, не подтвердилась как enabled или осталась неактивной после применения правил; шаг firewall завершился ошибкой, прежний `/etc/nftables.conf` и правила восстановлены, прежнее состояние автозапуска возвращено, SSH drop-in откатан. Проверьте `systemctl status nftables`, `journalctl -u nftables`, `nft -c -f /etc/nftables.conf` и повторите запуск.

**`Debian Backports kernel ... was not installed`.** Пакеты `linux-image-<arch>`/`linux-headers-<arch>` не установились из `bookworm-backports` (нет сети к `deb.debian.org`, другая архитектура). Скрипт останавливается; источник Backports уже записан.

**Порт из `--allow`/профиля не открыт.** Проверьте `nft list table inet vps_universal` и `ss -tulpn`: сервис должен слушать порт. Docker-контейнеры публикуют порты собственными правилами в обход input; для них смотрите `docker ps` и `ss -tulpn`.

**`--docker` установлен, но вход в Docker без sudo не работает.** Нужно перелогиниться после добавления в группу `docker` (или выполнить `newgrp docker`).

**`Not enough free space for /swapfile`.** На файловой системе каталога `/swapfile` не хватает места (нужен размер swap + 10% или 256 MiB, минимум 512 MiB). В авто-режиме шаг пропускается с предупреждением, при явном `--swap-size-gb` скрипт завершается ошибкой. Освободите место, выберите размер меньше или запустите с `--no-swap`/`--skip-swap`.

**Нет входа по SSH после запуска.** Через консоль провайдера проверьте `sshd -T | grep -E '^(allowusers|port) '` и `nft list table inet vps_universal`: вход разрешен только оператору по ключу на порту из `--ssh-port`. Временно вернуть прежний SSH: `rm /etc/ssh/sshd_config.d/00-vps-universal-hardening.conf && sshd -t && systemctl restart ssh`; правила nftables при необходимости удалите `nft delete table inet vps_universal`.

**Swap не создан.** Проверьте причину в логе: на VPS с RAM больше 2 GiB авто-политика swap не создает (нужен явный `--swap-size-gb N`); с `--skip-swap`/`--no-swap` создание отключено; уже есть активный swap или существует неактивный `/swapfile` — скрипт не перезаписывает его, чтобы не потерять данные; вместо обычного файла на месте `/swapfile` лежит каталог или символическая ссылка — скрипт отказывается его трогать. Проверьте `swapon --show` и `ls -l /swapfile`.

### Ошибка setlocale при входе по SSH

Предупреждение `cannot change locale (ru_RU.UTF-8)` означает, что сессия запрашивает локаль, которой нет на сервере. Например, SSH-клиент передает `LC_ALL`, `LC_CTYPE` или `LC_MESSAGES`, а минимальный образ Debian содержит только `C` и `C.UTF-8`. Скрипт генерирует `en_US.UTF-8` и `ru_RU.UTF-8` шагом локалей и проверяет их через `locale -a`; `export LC_ALL=C` внутри скрипта защищает только его собственные команды.

Чтобы исправить уже настроенный сервер без повторного запуска всего профиля, выполните в Bash (если открыт Fish, сначала запустите `bash`):

```bash
sudo env LC_ALL=C LANG=C apt-get update
sudo env LC_ALL=C LANG=C apt-get install -y locales
sudo env LC_ALL=C LANG=C bash <<'EOF'
set -euo pipefail
touch /etc/locale.gen
for name in en_US ru_RU; do
    sed -i -E "/^[[:space:]#]*${name}\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)/d" /etc/locale.gen
    printf '%s.UTF-8 UTF-8\n' "$name" >> /etc/locale.gen
done
locale-gen --keep-existing
locale -a | grep -Ei '^(en_US|ru_RU)\.(utf8|utf-8)$'
EOF
```

В результате должны появиться `en_US.utf8` и `ru_RU.utf8`. Откройте новую SSH-сессию и проверьте `locale`: предупреждений быть не должно. Перезагрузка сервера и перезапуск SSH не требуются. Для другой клиентской локали добавьте соответствующую строку в `/etc/locale.gen`. Описание механизма: [Debian locale-gen(8)](https://manpages.debian.org/trixie/locales/locale-gen.8.en.html).

## См. также

- [README](../README.md) — выбор скрипта, быстрый старт, [Версии и выпуски](../README.md#версии-и-выпуски).
- [Вся документация](README.md) — оглавление `docs/`.
- [`optimize_vps.sh`](README_VPS.md) — полный VPS с dev-стеком, Fish + Starship, UFW и служебными скриптами.
- [Мини-ПК](README_MINI_PC.md), [WSL2](README_WSL2.md) — другие профили репозитория.
- [Обновление до Debian 13](README_UPGRADE.md) — если на сервере Debian 11 или 12 и нужен Debian 13 до настройки.
- [Устройство репозитория](ARCHITECTURE.md), [CHANGELOG](../CHANGELOG.md), [SECURITY](../SECURITY.md), [CONTRIBUTING](../CONTRIBUTING.md), [LICENSE](../LICENSE).

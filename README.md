<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.svg">
    <img src="docs/assets/banner-light.svg" alt="optimize-debian: настройка Debian 12/13 одной командой для VPS, универсального VPN-хоста, мини-ПК и WSL2 и обновление Debian 11/12 до 13; проверки sshd -T, visudo -cf, SHA-256 загрузок и sysctl BBR + fq" width="100%">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/snaplyze/optimize-debian/actions/workflows/ci.yml"><img src="https://github.com/snaplyze/optimize-debian/actions/workflows/ci.yml/badge.svg?branch=main" alt="Checks"></a>
  <a href="https://github.com/snaplyze/optimize-debian/releases/latest"><img src="https://img.shields.io/github/v/release/snaplyze/optimize-debian?sort=date&display_name=tag&label=%D0%B2%D1%8B%D0%BF%D1%83%D1%81%D0%BA" alt="Последний выпуск"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/snaplyze/optimize-debian" alt="Лицензия"></a>
  <a href="docs/README.md"><img src="https://img.shields.io/badge/Debian-12%20%7C%2013-A81D33" alt="Debian 12 | 13"></a>
</p>

Bash-скрипты, которые настраивают чистую Debian 12/13 под VPS, универсальный VPN-хост, мини-ПК Intel N5095 и WSL2 и обновляют Debian 11/12 до 13. Каждый скрипт — один файл: его запускают от root на целевой машине одной командой, а что именно он меняет, описано в руководстве. Debian 11 (bullseye) достиг EOL 2026-08-31: `upgrade-to-debian13.sh` предупреждает об отсутствии security-обновлений, принимает архивные источники `archive.debian.org`, отключает `bullseye-security` и сохраняет маршрут `11 → 12 → 13`. Все `optimize_*.sh` дополнительно настраивают терминал в стиле Noctalia LightGray: Fish + Starship с палитрой `noctalia`, JetBrainsMono Nerd Font, конфиги kitty, fontconfig и atuin; в универсальном хосте это включается флагом `--terminal`.

[Какой скрипт выбрать](#какой-скрипт-выбрать) · [Быстрый старт](#быстрый-старт) · [Как работает скрипт](#как-работает-скрипт) · [Возможности](#возможности) · [Безопасность](#безопасность) · [Версии и выпуски](#версии-и-выпуски) · [Документация](#документация) · [Решение частых проблем](#решение-частых-проблем) · [Участие в разработке](#участие-в-разработке) · [Лицензия](#лицензия)

## Какой скрипт выбрать

| Скрипт | Для чего | Debian | Версия скрипта | Руководство |
|---|---|---|---|---|
| `optimize_vps.sh` | VPN-сервер на VPS с 1–4 GB RAM: ядро Debian Backports, sysctl под 10 Гбит/с, терминал Noctalia LightGray (Fish + Starship), Go, Node.js/fnm, Docker, закалка SSH, Fail2Ban, UFW | 12, 13 | 3.2.0 | [руководство](docs/README_VPS.md) |
| `optimize_vps_universal.sh` | Универсальный VPN-хост: nftables и профили портов, адаптивный sysctl, Fail2Ban, unattended-upgrades, адаптивный swap на VPS с RAM до 2 GiB, Docker и терминал Noctalia LightGray (`--terminal`) | 12, 13 | 2.2.0 | [руководство](docs/README_VPS_UNIVERSAL.md) |
| `optimize_mini_pc.sh` | Домашний и медиасервер на Intel N5095: ядро Debian Backports, Intel QuickSync, Samba, Docker, терминал Noctalia LightGray (Fish + Starship) | 12, 13 | 2.2.0 | [руководство](docs/README_MINI_PC.md) |
| `optimize_wsl2.sh` | WSL2 для разработки и ML: systemd в `wsl.conf`, терминал Noctalia LightGray (Fish + Starship), Go, Node.js/fnm, Docker, NVIDIA Container Toolkit и CUDA | 12, 13 | 4.3.0 | [руководство](docs/README_WSL2.md) |
| `upgrade-to-debian13.sh` | Обновление серверной Debian до 13 с бэкапом и проверкой SSH после каждого шага; не для WSL2 | 11, 12 | 2.1.0 | [руководство](docs/README_UPGRADE.md) |

Версия скрипта — значение `SCRIPT_VERSION` в его коде; `bash <скрипт> --help` печатает ее без root. Четыре `optimize_*.sh` при запуске проверяют версию Debian и на любой другой завершаются сразу.

Все `optimize_*.sh` при настройке локалей генерируют `en_US.UTF-8` и `ru_RU.UTF-8`, чтобы SSH-сессии с английским или русским окружением работали без предупреждений `setlocale`. `optimize_vps_universal.sh` делает это автоматически, сохраняя системный язык; в Mini PC и WSL2 шаг можно отключить. Выбор языка в VPS, Mini PC и WSL2 задает значение по умолчанию через `update-locale`, без постоянного `LC_ALL`. Для уже настроенного сервера см. [исправление ошибки локали](docs/README_VPS_UNIVERSAL.md#ошибка-setlocale-при-входе-по-ssh).

## Быстрый старт

> [!WARNING]
> Скрипты меняют ядро, пользователей, sudoers, SSH, firewall и sysctl. Запускайте их только на целевой машине от root; на рабочей станции не запускайте ни от root, ни через `sudo`. Перед запуском сделайте снимок VM или бэкап. `bash <скрипт> --help` печатает справку без root и ничего не меняет.

Команды ниже запускают текущую версию из `main`. `curl -fsSL` останавливается на ошибке HTTP, а шаги всех четырех `optimize_*.sh` начинаются только после того, как скрипт загружен целиком: оборванная загрузка ничего не меняет.

> [!TIP]
> Чтобы запустить закрепленный выпуск, замените в адресе `main` на его тег (см. [Версии и выпуски](#версии-и-выпуски)).

### VPS

```bash
# Быстрый запуск (bash + curl)
bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps.sh)

# Или скачайте и запустите
wget https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps.sh
chmod +x optimize_vps.sh
sudo ./optimize_vps.sh
```

### Универсальный VPN-хост

```bash
# Целевой пользователь: без --user это пользователь, запустивший sudo (SUDO_USER);
# от root без sudo --user обязателен (root как целевой пользователь не допускается).
# Задайте имя оператора один раз (замените ops на свое):
OPERATOR=ops

# Быстрый запуск (bash + curl, под root): база только с SSH
bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps_universal.sh) --user "$OPERATOR" --yes

# Или скачайте и запустите
wget https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps_universal.sh
chmod +x optimize_vps_universal.sh
sudo ./optimize_vps_universal.sh --yes

# Профиль WireGuard: 51820/udp, forwarding и NAT (сам WireGuard ставится отдельно)
sudo ./optimize_vps_universal.sh --profile wireguard --yes

# Если пользователя нет, его можно создать сразу
sudo ./optimize_vps_universal.sh --user "$OPERATOR" --create-user \
  --ssh-public-key 'ssh-ed25519 AAAA... your-key' --yes

# Docker CE только по флагу --docker; swap по умолчанию создается на VPS с RAM до 2 GiB
sudo ./optimize_vps_universal.sh --docker --yes
sudo ./optimize_vps_universal.sh --swap-size-gb 2 --yes
sudo ./optimize_vps_universal.sh --no-swap --yes

# Другие профили и порты: xray, openvpn, ipsec, docker, --allow tcp:PORT/udp:PORT
sudo ./optimize_vps_universal.sh --profile xray --tproxy --yes

# Терминальный профиль Noctalia LightGray в универсальном хосте
sudo ./optimize_vps_universal.sh --terminal --yes
```

### Mini PC

```bash
# Быстрый запуск (bash + curl)
bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_mini_pc.sh)

# Или скачайте и запустите
wget https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_mini_pc.sh
chmod +x optimize_mini_pc.sh
sudo ./optimize_mini_pc.sh
```

### WSL2

```bash
# Только Debian 12 или Debian 13 под WSL2

# Подготовка в Windows PowerShell
wsl --update
wsl --set-default-version 2

# Быстрый запуск (bash + curl)
bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_wsl2.sh)

# Или скачайте и запустите в WSL2
wget https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_wsl2.sh
chmod +x optimize_wsl2.sh
sudo ./optimize_wsl2.sh
```

### Обновление Debian 11/12 до 13

```bash
# Быстрый запуск (bash + curl)
bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/upgrade-to-debian13.sh)

# Или скачайте и запустите интерактивный апгрейд
wget https://raw.githubusercontent.com/snaplyze/optimize-debian/main/upgrade-to-debian13.sh
chmod +x upgrade-to-debian13.sh
sudo ./upgrade-to-debian13.sh

# Или без интерактивных подтверждений.
# Для Debian 11 скрипт остановится после 11 -> 12, чтобы дать сделать reboot.
sudo ./upgrade-to-debian13.sh --yes

# Только для лабораторных стендов: разрешить 11 -> 12 -> 13 без промежуточного reboot
sudo ./upgrade-to-debian13.sh --yes --allow-two-hop-no-reboot
```

> [!WARNING]
> Debian 11 (bullseye) достиг EOL 2026-08-31 и перенесен в архив: security-обновления больше не выпускаются. Скрипт отключает `bullseye-security`, принимает `archive.debian.org` и по-прежнему поддерживает маршрут `11 → 12 → 13`.

## Как работает скрипт

```mermaid
flowchart TD
    A["Загрузка целиком,<br>затем optimize_main"] --> C["Проверка: root,<br>Debian 12/13"]
    C -->|иначе| X["Выход без изменений"]
    C --> D["Меню компонентов"]
    D --> E["Шаги: пользователь,<br>Fish, ядро, Docker,<br>sysctl, UFW, SSH"]
    E --> F["Проверки шага:<br>sshd -t, sshd -T,<br>visudo -cf, SHA-256"]
    F -->|расхождение| R["Откат шага"]
    F -->|сошлось| G["Итог, лог,<br>предложение reboot"]
```

Так работают `optimize_mini_pc.sh` и `optimize_wsl2.sh` (WSL2 дополнительно проверяет, что это WSL; ядра, swap, UFW, Fail2Ban и закалки SSH у него нет — какие шаги есть у каждого скрипта, см. [Возможности](#возможности)). `optimize_vps.sh` меню компонентов не показывает: он спрашивает имя пользователя, ключ SSH, имя хоста, локаль и часовой пояс, ждет Enter после проверки входа по SSH, остальные шаги идут все. `optimize_vps_universal.sh` берет параметры из флагов и профилей, подтверждает запуск (без `--yes`) и выполняет один фиксированный проход `optimize_run_steps` через `optimize_main`. `upgrade-to-debian13.sh` идет своим маршрутом: проверки, бэкап в `/root/upgrade-backup-<TS>/`, шаги `11 -> 12` и `12 -> 13` с проверкой `sshd -t` и портов SSH после каждого, лог в `/var/log/debian-upgrade/`.

TUI: основной backend — Charmbracelet `gum`; если его нет, он скачивается с проверкой SHA-256, а при неудаче используется plain Bash prompt. `dialog` и `whiptail` не выбираются автоматически и доступны только через явный `TUI_BACKEND=dialog|whiptail`.

## Возможности

| Возможность | VPS | Универсальный | Mini PC | WSL2 |
|---|:---:|:---:|:---:|:---:|
| Ядро Debian Backports на Debian 12 | ✅ | ✅ `--kernel-backports` | ✅ | — |
| Терминал Noctalia LightGray: Fish + Starship (символы Nerd Font, палитра `noctalia`, статический конфиг), JetBrainsMono Nerd Font, конфиги kitty/fontconfig/atuin; `/bin/bash` остается login shell | ✅ | ✅ `--terminal` | ✅ | ✅ |
| sysctl: BBR + `fq`/`fq_codel`, Loose `rp_filter = 2` | ✅ | ✅ адаптивно по RAM | ✅ | ✅ |
| Буферы `rmem_max`/`wmem_max` | до 64 MB | 16–32 MB | 32 MB | 64 MB |
| Docker CE + Compose plugin | ✅ | ✅ только `--docker` | ✅ | ✅ |
| Закалка SSH: drop-in `00-*.conf`, проверка `sshd -T` | ✅ | ✅ | ✅ | — |
| Fail2Ban (`backend = systemd`, `python3-systemd`) | ✅ | ✅ | ✅ | — |
| Firewall | UFW | nftables, input drop | UFW | — |
| Профили портов и forward/NAT | — | ✅ | — | — |
| Модуль `nft_tproxy` по флагу | — | ✅ `--tproxy` | — | — |
| Swap-файл | по RAM | 1–2 GiB при RAM ≤ 2 GiB (авто); `--swap-size-gb` / `--no-swap` | 4 GB при 12 GB+ RAM | — |
| Синхронизация времени (существующий NTP или `systemd-timesyncd`) | ✅ | ✅ | ✅ | — |
| Локали `en_US.UTF-8` + `ru_RU.UTF-8` | ✅ | ✅ | ✅ | ✅ |
| Автообновления безопасности (`unattended-upgrades`) | ✅ | ✅ | ✅ | ✅ |
| Лимит journald | ✅ | ✅ по флагу | ✅ | ✅ |
| CPU governor `schedutil` | ✅ | — | ✅ | — |
| Go (закрепленная версия, SHA-256) | ✅ | — | ✅ | ✅ |
| Node.js LTS через fnm | ✅ | — | ✅ | ✅ |
| NVIDIA Container Toolkit + CUDA (`cuda-keyring`) | — | — | — | ✅ |
| Intel QuickSync (`intel-media-va-driver-non-free`, `vainfo`) | — | — | ✅ | — |
| Samba (`server min protocol = SMB2`) | — | — | ✅ по выбору | — |
| Служебные скрипты (monitor, cleanup; info — VPS и Mini PC, backup — WSL2) | ✅ | — | ✅ | ✅ |

В `optimize_vps_universal.sh` swap по умолчанию создается только на VPS с RAM до 2 GiB: 1 GiB при RAM до 1 GiB и 2 GiB при RAM 1–2 GiB; на больших хостах и при неизвестном размере RAM swap не создается. Активный swap и существующий `/swapfile` не перезаписываются, `--swap-size-gb N` задает размер явно, `--skip-swap` и `--no-swap` отключают создание. Это страховка от OOM на малых VPS, а не ускоритель.

Терминальный профиль общий для всех скриптов: Starship рендерится статически из конфигурации Noctalia LightGray (без `starship preset` во время запуска), Fish получает интерактивные хуки `starship`, `fzf`, `zoxide`, `atuin`, `direnv` (хук работает, только если утилита установлена; в универсальном хосте `fzf` по умолчанию не ставится) и сокращения Noctalia, а в `~/.config` пишутся `starship.toml`, `fish/config.fish`, `kitty/kitty.conf`, `kitty/themes/noctalia.conf`, `fontconfig/fonts.conf` и `atuin/config.toml` для root и целевого пользователя (или нового пользователя). Чужие файлы перед заменой копируются в `<файл>.backup.<время>.<суффикс>`, одинаковые не переписываются. Шрифт JetBrainsMono Nerd Font 3.5.1 ставится из закрепленного архива с проверкой SHA-256 в `/usr/local/share/fonts/JetBrainsMonoNerd`; пакет `fonts-jetbrains-mono` и доступные в выпуске Debian утилиты (`zoxide`, `direnv`, `duf`; на Debian 13 также `eza`, `git-delta`, `lazygit`, `atuin`) ставятся через APT. Конфиги kitty создаются всегда, даже если сам эмулятор терминала не установлен: `apt-get install kitty` подключит их без дополнительной настройки. Конфиги kitty совместимы с Debian 12 (kitty 0.26.5) и Debian 13 (kitty 0.41.1): ключ `cursor_trail` отсутствует в kitty 0.26.5, а `cursor_trail_color` — в обеих версиях, поэтому оба не используются и запуск `kitty --config` проходит без предупреждений о неизвестных ключах. Соответствие ключей спискам опций обоих выпусков проверяет `tests/test_shell_config.sh`.

Что ставит и настраивает каждый шаг, какие файлы пишет и как это откатить — в руководствах из раздела [Документация](#документация).

## Безопасность

- Закалка SSH пишется в drop-in `/etc/ssh/sshd_config.d/00-*.conf`: sshd берет первое прочитанное значение, поэтому `50-cloud-init.conf` с `PasswordAuthentication yes` ее не отменяет. После `sshd -t` действующие значения сверяются через `sshd -T`; при расхождении drop-in снимается и sshd не перезапускается.
- SSH-ключи и администратор проверяются до изменений: ключ должен разбираться `ssh-keygen -l -f` как одна строка `authorized_keys`, а существующий администратор — иметь UID >= 1000 и login-shell; `root` и системные учетные записи отклоняются. `authorized_keys` и `.bashrc` пишутся атомарно без перехода по символическим ссылкам, ключи не дублируются.
- `optimize_vps_universal.sh` пишет firewall только в nftables: проверяет правила `nft -c -f` до записи `/etc/nftables.conf`, заменяет только таблицу `inet vps_universal`, применяет `nft -f`, включает и запускает службу `nftables.service` с проверкой состояния, возвращает прежнее состояние автозапуска при ошибке и восстанавливает прежний файл, если применение, `enable`/`start` или проверка состояния службы завершились ошибкой. До изменений проверяются systemd/смена SSH-порта, `ssh.socket` и явный `ListenAddress` в `sshd_config`/`Include`-файлах; после перезапуска SSH проверяется фактическое прослушивание порта, а при сбое firewall прежний SSH drop-in возвращается и SSH перезапускается. UFW и `iptables-legacy` не используются.
- Файлы `/etc/sudoers.d/*` пишутся через временный файл с проверкой `visudo -cf`; при ошибке прежний файл остается без изменений. `sudo` и `visudo` обязательны до настройки sudoers и закалки SSH.
- Конфиги терминала и `/etc/wsl.conf` пишутся атомарно через временный файл в том же каталоге и `mv`; существующий чужой файл сохраняется в `*.backup.<время>.<суффикс>`, одинаковое содержимое не переписывается. Символическая ссылка заменяется, а не изменяется по месту; каталоги и файлы в домашнем каталоге с символической ссылкой в пути отклоняются.
- Starship 1.28.1 (на Debian 12 и 13 закрепленный релиз с SHA-256, пакет Debian не используется), fnm 1.39.0, Go 1.27.5, JetBrainsMono Nerd Font 3.5.1, gum 2.0.2 и `cuda-keyring` 1.1-1 закреплены по версии и SHA-256, записанной в скрипте; при несовпадении установка отклоняется. Исключение — Node.js: текущий LTS ставит fnm с nodejs.org по HTTPS, версия и сумма в репозитории не закреплены.
- Ключи репозиториев Docker и NVIDIA Container Toolkit принимаются только с закрепленным отпечатком основного ключа.
- Загрузки идут только по HTTPS (и при редиректах): каждая попытка — не дольше 15 минут (gum — 5), повторы начинаются только в пределах этого же времени, так что загрузка завершается не позже чем примерно через 30 минут (gum — 10). Временные файлы — в уникальных каталогах `mktemp -d`, которые удаляются после установки, при ошибке и при выходе скрипта, в том числе по сигналу.
- `unattended-upgrades` использует `Origins-Pattern` с `origin=Debian,codename=${distro_codename}-security,label=Debian-Security`; Fail2Ban в универсальном хосте банит через `nftables-multiport`/`nftables-allports` и загружает `nf_conntrack` до sysctl.
- Установка обязательных пакетов проверяется по `dpkg-query` (`install ok installed`) и бинарнику: ядро, Docker, sudo, fnm/Node; ошибка fnm или `chown` не считается успехом. Mini PC не зависит от `bc` для размера swap.
- `upgrade-to-debian13.sh` сохраняет `/etc/ssh`, `authorized_keys` и состояние firewall в `/root/upgrade-backup-<TS>/` (ошибка копирования останавливает обновление до изменений APT), сохраняет и возвращает hold-пакеты, проверяет active/enabled состояние firewall и активные правила, сравнивает OpenSSH через `dpkg --compare-versions`, удаляет сторонние строки `sources.list` и отклоняет suite-алиасы `stable`/`oldstable`/`testing`; для Debian 11 принимает `archive.debian.org` и отключает `bullseye-security` с предупреждением об EOL 2026-08-31; после каждого шага проверяет `sshd`, прослушивание прежних портов и firewall.

Об уязвимости сообщайте приватно, как описано в [SECURITY.md](SECURITY.md), а не через публичный issue.

## Версии и выпуски

- `main` — текущая версия. В него попадают только PR, прошедшие проверку `checks`, и команды этого README запускают именно его.
- Выпуск — снимок всех скриптов с тегом `vГГГГ.ММ.ДД` (второй выпуск за день — `vГГГГ.ММ.ДД.1`) и списком изменений на странице [Releases](https://github.com/snaplyze/optimize-debian/releases). Выпуски неизменяемы, а теги `v*` нельзя перенести или удалить, поэтому команда с тегом всегда запускает один и тот же код. Доступность всех пяти скриптов по URL опубликованного тега и их `--help` проверяет `bash tests/test_release_preflight.sh --tag <тег>`.
- Если версия из `main` повела себя не так, запустите предыдущий выпуск: замените `main` в адресе на его тег.

```bash
TAG=v2026.10.21.1   # последний выпуск: https://github.com/snaplyze/optimize-debian/releases/latest
bash <(curl -fsSL "https://raw.githubusercontent.com/snaplyze/optimize-debian/$TAG/optimize_vps.sh")
```

Выпуск `v2026.10.21.1` вышел до добавления `optimize_vps_universal.sh`, поэтому в нем этого скрипта еще нет — для универсального хоста используйте `main` до следующего выпуска.

Версии в заголовках скриптов (например, WSL2 4.3.0) относятся к отдельному скрипту, а тег выпуска — ко всему репозиторию. История изменений — в [CHANGELOG.md](CHANGELOG.md).

### Обновление

```bash
# Текущая версия из main; чтобы скачать выпуск, замените main на его тег
curl -fsSLO https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps_universal.sh
curl -fsSLO https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_vps.sh
curl -fsSLO https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_mini_pc.sh
curl -fsSLO https://raw.githubusercontent.com/snaplyze/optimize-debian/main/optimize_wsl2.sh
curl -fsSLO https://raw.githubusercontent.com/snaplyze/optimize-debian/main/upgrade-to-debian13.sh
```

## Документация

- [docs/README.md](docs/README.md) — оглавление документации.
- [docs/README_VPS.md](docs/README_VPS.md) — VPS: `optimize_vps.sh`.
- [docs/README_VPS_UNIVERSAL.md](docs/README_VPS_UNIVERSAL.md) — универсальный VPN-хост: `optimize_vps_universal.sh`.
- [docs/README_MINI_PC.md](docs/README_MINI_PC.md) — мини-ПК Intel N5095: `optimize_mini_pc.sh`.
- [docs/README_WSL2.md](docs/README_WSL2.md) — WSL2: `optimize_wsl2.sh`.
- [docs/README_UPGRADE.md](docs/README_UPGRADE.md) — обновление Debian 11 (EOL 2026-08-31, архив) или 12 до 13: `upgrade-to-debian13.sh`.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — устройство репозитория: встроенные копии `lib/`, `optimize_main`, тесты, CI, выпуски.
- [CHANGELOG.md](CHANGELOG.md) — выпуски и история версий скриптов.

## Решение частых проблем

<details>
<summary>Ошибка терминала VSCode Remote: <code>__vsc_update_env</code></summary>

При использовании VSCode Remote (WSL/SSH/Tunnels) может появиться ошибка:

```
__vsc_update_env:6: key: attempt to set associative array to scalar
```

Скрипты решают это сами: переход на Fish shell и чистый `.bashrc` устраняет конфликты `__vsc_update_env`. Если ошибка осталась, закройте все старые терминалы в VSCode и откройте новый (`Ctrl + ~`).

</details>

<details>
<summary>npm EACCES при установке глобальных пакетов</summary>

Скрипты ставят fnm в каталог пользователя, поэтому права доступа остаются корректными. Реализация рассчитана на чистую ОС и не переносит уже существующие конфигурации NVM.

Ручное исправление, если нужно:

```bash
sudo chown -R $(whoami):$(whoami) ~/.npm
sudo chown -R $(whoami):$(whoami) ~/.local/share/fnm
sudo chown -R $(whoami):$(whoami) ~/.config
```

</details>

<details>
<summary>WSL2: CUDA, contrib и вывод сведений о системе</summary>

`optimize_wsl2.sh` работает только на Debian 12 и 13 под WSL2. Путь репозитория CUDA выбирается по `VERSION_ID`: `debian12` или `debian13`. Пакет `cuda-keyring` ставится официальным методом NVIDIA, а его SHA-256 сверяется с суммой, закрепленной в скрипте; широкий метапакет `cuda` в WSL не используется. Go и Node.js/fnm включаются отдельными пунктами меню; `apt-transport-https` не требуется.

Что делает скрипт для CUDA, по шагам:

```bash
# Включение contrib (обязательно для Debian)
add-apt-repository contrib

# Установка keyring пакета (рекомендовано NVIDIA); скрипт сверяет его SHA-256
# с суммой, закрепленной для debian12 или debian13, и только затем устанавливает
curl -fsSL -o cuda-keyring_1.1-1_all.deb https://developer.download.nvidia.com/compute/cuda/repos/debian${VERSION_ID}/x86_64/cuda-keyring_1.1-1_all.deb
dpkg -i cuda-keyring_1.1-1_all.deb

# Установка CUDA
apt update
apt install cuda-toolkit
```

Сведения о системе: скрипт сначала пытается использовать `fastfetch`, затем `neofetch`, а если ни один пакет недоступен — пропускает этот шаг без ошибки. `fastfetch` предпочтителен: написан на C, активно поддерживается, гибче настраивается и официально доступен в Debian 13.

</details>

<details>
<summary>Обновление до Debian 13 на облачной VM</summary>

`upgrade-to-debian13.sh` не переписывает настройку сети под конкретный cloud image. Ошибки вида `networking.service failed` после перезагрузки могут быть особенностью образа или VM, а не самого обновления; разбор идет на уровне VM (serial console, восстановление из `/root/upgrade-backup-*`). Подробнее — в [docs/README_UPGRADE.md](docs/README_UPGRADE.md).

</details>

## Участие в разработке

Вопросы, ошибки, задачи и ход работ — в [issues](https://github.com/snaplyze/optimize-debian/issues) (трекер — единственный источник задач, локальных планов в репозитории нет); уязвимости — по [SECURITY.md](SECURITY.md). Правила изменений, коммитов и PR — в [CONTRIBUTING.md](CONTRIBUTING.md), устройство репозитория — в [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Проверка перед PR, из корня репозитория и не от root:

```bash
for f in *.sh lib/*.sh tests/*.sh tests/lib/*.sh; do bash -n "$f" || echo "FAIL: $f"; done
shellcheck -- *.sh lib/*.sh tests/*.sh tests/lib/*.sh
python3 scripts/sync_embedded.py --check
for test in tests/*.sh; do bash "$test" || echo "FAIL: $test"; done
```

`bash -n` проверяет только первый переданный файл, поэтому синтаксис проверяется по одному файлу. Те же проверки выполняет CI (`.github/workflows/ci.yml`) на self-hosted раннере с меткой `ci-linux` для push в `main` и PR владельца из этого же репозитория; для других источников проверка `checks` падает на GitHub-hosted раннере, не исполняя их код. Запуски из форков требуют одобрения владельца — не одобряйте их: PR из форка исполняет свой вариант workflow. Вклад из форка владелец проверяет, перенеся его в ветку этого репозитория.

Каждый `optimize_*.sh` работает одним файлом: `lib/common.sh` и `lib/tui.sh` подключаются, только если лежат рядом, иначе работают встроенные копии нужных функций. Встроенные копии генерирует `python3 scripts/sync_embedded.py`; `python3 scripts/sync_embedded.py --check` проверяет актуальность без изменения файлов, а `tests/test_embedded_copies.sh` сверяет копии с `lib/` по `declare -f`.

## Лицензия

MIT, см. [LICENSE](LICENSE).

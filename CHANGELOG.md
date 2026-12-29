# История изменений

Формат — [Keep a Changelog 1.1.0](https://keepachangelog.com/ru/1.1.0/). Выпуск репозитория — тег `vГГГГ.ММ.ДД` (второй выпуск за день — `vГГГГ.ММ.ДД.1`) и запись на странице [Releases](https://github.com/snaplyze/optimize-debian/releases); выпуски неизменяемы. У скриптов есть свои версии (`SCRIPT_VERSION` в коде): они относятся к отдельному скрипту, а тег выпуска — ко всему репозиторию. Записи до первого выпуска собраны в разделе «История версий скриптов до выпусков».

## [Не выпущено]

## [v2026.12.29] - 2026-12-29

Выпуск с универсальным VPN-хостом Debian 12/13, терминальным профилем Noctalia LightGray, генератором встроенных копий `lib/` и исправлениями аудита 2026-12-23.

### Добавлено
- Общий терминальный профиль Noctalia LightGray во всех `optimize_*.sh`: статический Starship (`palette = "noctalia"`, `add_newline = false`, полный блок `[palettes.noctalia]` без `starship preset`), Fish с интерактивными хуками `starship`/`fzf`/`zoxide`/`atuin`/`direnv` и сокращениями Noctalia, JetBrainsMono Nerd Font 3.5.1 (закрепленный архив с SHA-256 в `/usr/local/share/fonts/JetBrainsMonoNerd`), конфиги `kitty/kitty.conf`, `kitty/themes/noctalia.conf`, `fontconfig/fonts.conf` и `atuin/config.toml`. Запись атомарная: чужие файлы копируются в `<файл>.backup.<время>.<суффикс>`, одинаковые не переписываются, симлинк заменяется. В `optimize_vps_universal.sh` профиль включается флагом `--terminal`.
- `optimize_vps_universal.sh` (2.1.0) — универсальный VPN-хост Debian 12/13 вместо Amnezia-профиля: оператор и ключи SSH, закалка SSH с `sshd -t`/`sshd -T` и откатом, локали, синхронизация времени, `unattended-upgrades` только для безопасности, Fail2Ban с `backend = systemd`, адаптивный sysctl по RAM (BBR, `fq`/`fq_codel`, буферы 16–32 МиБ, conntrack 32768–131072), nftables с `nft -c -f` и откатом `/etc/nftables.conf`, профили `wireguard`, `xray`, `openvpn`, `ipsec`, `docker`, флаги `--allow tcp:PORT`/`udp:PORT`, `--forward`, `--forward-ipv6`, `--tproxy`, `--kernel-backports`, `--terminal`, адаптивный swap по умолчанию для VPS с RAM до 2 GiB (1 GiB при RAM до 1 GiB, 2 GiB при 1–2 GiB; `--swap-size-gb`, `--skip-swap`/`--no-swap`), opt-in vanilla Docker CE (`--docker`), `--journald-limit`, `--help`/`--version` без root.
- `optimize_vps_universal.sh`: безопасное транзакционное создание swap — проверка свободного места, пропуск авто-режима при нехватке места и ошибка при явном размере, сохранение активного swap и существующего `/swapfile`, отказ для каталога/символической ссылки на месте `/swapfile`, откат при сбое `mkswap`/`swapon`/записи fstab, одна строка в `/etc/fstab`, `vm.swappiness = 10`.
- `docs/README_VPS_UNIVERSAL.md` — руководство универсального хоста; `tests/test_vps_universal.sh` — поведенческие тесты флагов, профилей, sysctl по RAM, nftables, SSH, адаптивного swap, Docker, `--terminal` и гигиены.

### Изменено
- README, `AGENTS.md`, `CONTRIBUTING.md`, `docs/README.md`, `docs/ARCHITECTURE.md`, руководства других профилей и шаблоны issue/PR переведены на универсальный хост; из README, руководств, шаблонов и картинок (`docs/assets/banner-*.svg`, `social-preview.svg`/`.png`) убраны упоминания прежнего бренда Amnezia, добавлен терминальный профиль и обновлена матрица возможностей.
- Реестр задач перенесен в GitHub Issues и вехи; замороженный `docs/plan.md` удален, ссылки на локальные планы убраны, правила трекера и актуальные сведения о проекте, CI и оркестрации внесены в `AGENTS.md`, `CONTRIBUTING.md`, `README.md`, `docs/ARCHITECTURE.md` и шаблоны issue/PR.
- Закрепленные версии: Starship 1.28.1, Go 1.27.5, JetBrainsMono Nerd Font 3.5.1, gum 2.0.2 (fnm 1.39.0 и `cuda-keyring` 1.1-1); Starship ставится закрепленным релизом на Debian 12 и 13, старый пакет Debian не используется.
- `optimize_vps.sh` 3.2.0, `optimize_mini_pc.sh` 2.2.0, `optimize_wsl2.sh` 4.3.0, `optimize_vps_universal.sh` 2.2.0, `upgrade-to-debian13.sh` 2.1.0: установка шрифтов и конфигов терминала, атомарная запись с бэкапом, HTTPS-запросы публичного IP, бэкапы `/etc/ssh/sshd_config` и `/etc/sysctl.conf` с временем в имени; исправления аудита 2026-12-23.
- CI: `Runner preflight` проверяет non-root, обязательные инструменты и user namespace; доверенные push и PR владельца идут на self-hosted раннер `ci-linux` (GARM), остальные — на `ubuntu-latest` с падением до checkout; ShellCheck обновлен до 0.12.0, добавлен actionlint 1.7.12, `actions/checkout` обновлен до v7.0.1 по SHA; Lint и Tests идут параллельно в job `checks`, любой `SKIP:` в тестах в CI считается ошибкой; шаг Syntax и ShellCheck включают `tests/lib/*.sh`.
- Безопасность: SSH-ключ проверяется одной строкой через `ssh-keygen -l -f`, администратор — UID >= 1000 и login-shell, `authorized_keys` и `.bashrc` пишутся атомарно без перехода по симлинкам, каталоги с симлинками отклоняются; `sudo`/`visudo` обязательны до sudoers и закалки SSH; автообновления используют `Origins-Pattern` Debian security-origin; Fail2Ban универсального хоста банит через nftables и загружает `nf_conntrack`; preflight универсального хоста проверяет systemd, `ssh.socket`, `ListenAddress` и порт до изменений, проверяет прослушивание SSH и откатывает SSH drop-in при сбое nftables.
- Исправлено: очистка VPS не удаляет ядра вручную (только `apt-get autoremove --purge`); plain-prompt при EOF не принимает умолчание; Fish всех профилей получает `FNM_PATH`; WSL2 объединяет `/etc/wsl.conf` и `docker/daemon.json` с сохранением ключей и бэкапом, пишет unattended-конфиги с бэкапом, требует режим 700 для `XDG_RUNTIME_DIR` ssh-agent и проверяет статус/chown fnm; установки Starship, Nerd Font, gum, APT-ключа и Go атомарны, Go возвращается при прерывании; обязательные пакеты (ядро, Docker, sudo, база универсального хоста) проверяются по `install ok installed`, fnm/Node — по статусу и бинарнику; Mini PC считает swap через `awk` без `bc` (не меньше 2 GiB), security-пакеты ставятся независимо от base utils; universal сохраняет пары legacy drop-in при откате и ограничивает swap 1–1024 GiB; тест root-guard подменяет `optimize_run_steps`, пины gum/Starship/Go/fnm/Nerd Font/ключей проверяются точными значениями; удалены дубли (swap-кейсы и `list_repository_files` вынесены в `tests/lib/`, мертвая `tui_has_visual_backend`, дубли логов и неопределенный `$KERNEL_VERSION`, выровнены номера шагов VPS); внешние ссылки Markdown проверяются по allowlist, добавлен релизный preflight, усилены поведенческие тесты upgrade-путей и cleanup тестовых пропусков.
- `optimize_vps_universal.sh` 2.2.0: preflight смены `--ssh-port` проверяет явные `ListenAddress` в `sshd_config` и `Include`-файлах, а не значения `sshd -T`, где OpenSSH 10 на Debian 13 показывает неявные `0.0.0.0:22` и `[::]:22`; ложный отказ на штатной Debian 13 исправлен, добавлен regression-тест.
- `optimize_vps_universal.sh`: после применения правил nftables служба `nftables.service` включается, запускается и проверяется (`is-enabled`/`is-active`, в том числе при повторном запуске); ошибка `enable`/`start`/проверки состояния завершает шаг firewall ошибкой, снимает загруженную таблицу, восстанавливает прежний `/etc/nftables.conf` и прежнее состояние автозапуска службы и откатывает SSH, а без systemd предупреждает, что правила действуют до перезагрузки и загружаются вручную через `nft -f /etc/nftables.conf`. Добавлены поведенческие тесты и обновлено руководство.
- `upgrade-to-debian13.sh`: успешное завершение больше не возвращает код 1 из-за `((attempts++))` под `set -e` в `cleanup_logging` (заменено на `attempts=$((attempts + 1))`), добавлен regression-тест; бэкап SSH/firewall и APT теперь fail closed (ошибка копирования останавливает обновление до изменений), сохраняются и восстанавливаются hold-пакеты, проверяются active/enabled состояния firewall и активные правила, ошибка `nft -c -f` останавливает обновление; OpenSSH сравнивается через `dpkg --compare-versions` (более новая версия из backports принимается); неофициальные строки `sources.list` удаляются атомарно с сохранением прав/владельца и записью в лог, suite-алиасы `stable`/`oldstable`/`oldoldstable`/`testing` останавливают обновление до `apt-get update`; Debian 11 (EOL 2026-08-31): принимается `archive.debian.org`, `bullseye-security` отключается с предупреждением, маршрут 11 → 12 → 13 сохранен.
- `docs/plan.md`: из текущего текста SWAP-1 удален адрес production-сервера (история Git не переписывалась — отдельное решение владельца); записаны статусы и проверки задач аудита 2026-12-23.
- `SECURITY.md`: отмечено исключение Node.js LTS (ставится fnm с nodejs.org без пина) и уточнены закрепленные загрузки.
- Документация: исправлены устаревшие версии и команды, обновлены шаги, таблицы файлов и отката, убраны устаревшие упоминания прежнего бренда; в руководстве универсального хоста отмечено, что выпуск `v2026.10.21.1` еще не содержит `optimize_vps_universal.sh`.
- `optimize_vps_universal.sh`: удалена устаревшая переменная `nft_tmp`; исправлены условия conntrack при `--forward-ipv6` в документации.
- Документация: записан аудит кодовой базы 2026-12-23 (карта, матрица, находки и очередь) и исправлены подтвержденные неточности README, руководств, ARCHITECTURE, CONTRIBUTING и шаблона issue (Starship на Debian 13, setlocale-regex, бэкапы, `declare -f`, WSL2 APT, требования к сети).
- Конфиги kitty (`lib/common.sh` и встроенные копии в `optimize_*.sh`): убраны ключи `cursor_trail` (отсутствует в kitty 0.26.5 Debian 12) и `cursor_trail_color` (отсутствует в kitty 0.26.5 и 0.41.1 Debian 12/13), которые kitty игнорирует с предупреждением; оставлены `repaint_delay` и `sync_to_monitor`. Добавлен тест `tests/test_shell_config.sh`, сверяющий все ключи конфига и темы с полными списками ключей парсера kitty 0.26.5 и 0.41.1 (`tests/lib/kitty-options-*.txt`); запуск `kitty --config` проверен в Debian 12/13 VM под X11 (Xvfb).
- Встроенные копии `lib/` в `optimize_*.sh` теперь генерирует `scripts/sync_embedded.py`: он переписывает блоки между маркерами по вызовам функций с транзитивными зависимостями (верхнеуровневые константы TUI сохраняются), поддерживает `--check` без изменения файлов; неиспользуемые копии удалены (238 → 234). Добавлен `tests/test_embedded_generator.sh` (идемпотентность, обнаружение расхождения, перегенерация, добавление и удаление зависимостей); `AGENTS.md`, `CONTRIBUTING.md`, `docs/ARCHITECTURE.md` и `README.md` обновлены.

### Удалено
- Профиль `amnezia` из `optimize_vps_universal.sh` (порт 443/tcp и 8443/udp при необходимости открываются через `--allow` и `--forward`); удалены `optimize_amnezia_host.sh`, `docs/README_AMNEZIA_HOST.md` и `tests/test_amnezia_host_profile.sh`.
- Упоминания прежнего бренда в README, руководствах, шаблонах issue/PR и изображениях; внутренняя совместимость со старыми SSH drop-in по заголовку сохранена.

## [v2026.10.21.1] - 2026-10-21

Второй выпуск: оформление и документация, файлы сообщества и исправления, найденные при сверке документов с кодом (`docs/plan.md`, этап «Оформление и документация 2026-10-21»).

### Добавлено
- `LICENSE` (MIT), `SECURITY.md` с приватным каналом для сообщений об уязвимостях, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, формы issue и шаблон PR.
- `CHANGELOG.md`; история версий перенесена сюда из README.
- Баннер README для светлой и темной темы и картинка для соцсетей в `docs/assets/`.
- `docs/README.md` — оглавление документации, `docs/ARCHITECTURE.md` — устройство репозитория.
- Проверка относительных ссылок документации (`tests/test_docs_links.sh`); проверка пробелов в конце строк перенесена из шага CI `Whitespace` в `tests/test_repository_hygiene.sh` и охватывает все дерево; пробелы в конце строк удалены из `optimize_mini_pc.sh`, `optimize_wsl2.sh` и `optimize_vps.sh`.
- `.editorconfig`; расширенный `.gitattributes`; тест версий скриптов в таблице README.
- `optimize_vps.sh` (3.0.0) и `optimize_mini_pc.sh` (2.0.0) получили `SCRIPT_VERSION`; `--help` всех пяти скриптов печатает версию.

### Изменено
- README переоформлен: таблица выбора скрипта, быстрый старт по скриптам, схема работы, матрица возможностей, значки CI, выпуска и лицензии; команды запуска те же.
- Руководства `docs/README_*.md` приведены к единой структуре.
- Ссылки на GitHub Discussions убраны: вопросы и ошибки — issues, уязвимости — `SECURITY.md`.

### Исправлено
- `optimize_amnezia_host.sh --kernel-backports` останавливался на шаге ядра (`detect_debian_version: command not found`); теперь версия берется из `/etc/os-release`.
- `optimize_vps.sh` на Debian 13 печатал пустую версию ядра в сообщении о шаге ядра.
- `optimize_wsl2.sh`: автозапуск ssh-agent без пользовательского systemd создавал `~/.bash_profile`, после чего login-bash не читал `~/.profile` и `~/.bashrc` (пропадал автопереход в Fish), а для root шаг падал; теперь агент запускает `/etc/profile.d/wsl2-ssh-agent.sh` для login-оболочек, блок прежних версий удаляется.
- `optimize_wsl2.sh`: повторный запуск в тот же день затирал копию `/etc/wsl.conf`; теперь имя копии содержит время.

## [v2026.10.21] - 2026-10-21

Первый закрепленный выпуск всего репозитория. Все скрипты в нем проверены CI. После первоначальной публикации 2026-09-04 код прошел аудит 2026-10-20, и найденные задачи закрыты (`docs/plan.md`).

### Безопасность
- SSH-закалка VPS, мини-ПК и Amnezia пишется в drop-in `00-*.conf`. sshd берет первое прочитанное значение, поэтому, например, `50-cloud-init.conf` с `PasswordAuthentication yes` ее больше не отменяет. После `sshd -t` действующие значения сверяются через `sshd -T`; если они расходятся, закалка откатывается без перезапуска SSH. Файл `99-*.conf` прежних версий удаляется.
- Starship, fnm, Go, gum и `cuda-keyring` устанавливаются только из закрепленной версии, проверенной по SHA-256. Ключи Docker и NVIDIA принимаются только с закрепленным отпечатком. Загрузки идут только по HTTPS, с пределом времени, во временные каталоги, которые удаляются после установки.
- sudoers записывается атомарно, с проверкой `visudo -cf`. Мини-ПК закаляет SSH только после `sshd -t`, с откатом. Samba открыт только для локальной сети и принимает только NTLMv2.
- Amnezia не создает пользователя, пока не найден источник SSH-ключей. Порядок изменений SSH и firewall не отрезает текущую сессию.

### Исправлено
- Шаги VPS, мини-ПК и WSL2 начинаются только после полной загрузки скрипта. `--help` работает без root.
- Общие APT-хелперы: ошибка установки останавливает шаг, ядро из Debian Backports ставится, ожидание блокировки dpkg не зависит от `fuser`, `apt-get update` выполняется один раз.
- Синхронизация времени проверяется по `NTPSynchronized`. Уже установленная служба времени сохраняется.
- Повторный запуск не плодит конфигурацию и не пересоздает swap-файл нужного размера. Неудачный `swapoff` не останавливает скрипт и не удаляет активный файл. Конфиги Fish и Bash общие, `.bashrc` копируется только один раз, если он чужой.
- Прерванная загрузка gum не оставляет временный каталог.
- `upgrade-to-debian13.sh`: источники старого релиза убираются, включая официальный `.list` с опциями `[...]`, в которых есть пробелы; бэкап проверяется, порты SSH и права файлов источников сохраняются.

### Изменено
- Значения sysctl, read-ahead и `dirty_ratio` в документах приведены к коду. Версия WSL2 — 4.1.0.
- CI на self-hosted раннере; `main` принимает только PR с пройденной проверкой `checks`.

Не проверено: arm64, WSL2 с GPU, полный интерактивный прогон на настоящей машине (проверки шли на контейнерах Debian 12/13).

## История версий скриптов до выпусков

### Amnezia Host Baseline v0.3.0 - 2026-09-04
- **10 Gbps сетевой стек:** BBR, fq pacing, адаптивные BDP буферы (32–64MB), очереди пакетов (`netdev_max_backlog=32768`, `somaxconn=32768`), conntrack до 262k соединений, ulimits по nofile до 524k
- **Fish Shell + Starship:** интерактивный современный shell со Starship и пресетом `nerd-font-symbols`; гибридная интеграция через `~/.bashrc` сохраняет `/bin/bash` в `/etc/passwd`, предотвращая сбои Amnezia App при SSH-автоматизации
- **Debian Backports kernel:** опциональное официальное LTS ядро через `--kernel-backports` (amd64/arm64)
- **Security & Systemd:** Fail2Ban с установкой `python3-systemd` для journald на Debian 12/13, UFW с `DEFAULT_FORWARD_POLICY="ACCEPT"` для бесшовной маршрутизации VPN
- **Security Audit 2026:** атомарная валидация sudoers (`visudo -cf`), безопасное определение домашних каталогов (`getent passwd`), Loose `rp_filter = 2` для асимметричного VPN-роутинга, современный `KbdInteractiveAuthentication no`
- **CLI флаги:** поддержка `--ssh-port`, `--xray-port`, `--amneziawg-port`, `--skip-fish`, `--kernel-backports` с валидацией портов

### VPS v3.0.0 - 2026-09-04
- **Debian Backports kernel:** замена XanMod на официальный репозиторий `bookworm-backports` (LTS ядро, полная поддержка amd64 и arm64)
- **Fish + Starship:** интерактивный современный shell со Starship (`nerd-font-symbols`), гибридный запуск через `~/.bashrc` (сохраняет `/bin/bash` в `/etc/passwd`)
- **10 Gbps сетевой стек:** адаптивные BDP буферы (rmem/wmem до 64MB), очереди `netdev_max_backlog=32768`, `somaxconn=32768`, conntrack до 262k
- **Безопасность:** Fail2Ban с `python3-systemd`, UFW с `DEFAULT_FORWARD_POLICY="ACCEPT"`
- **Persistent Modules:** гарантированная загрузка `tcp_bbr`, `tun`, `wireguard` через `/etc/modules-load.d/`
- **Security Audit 2026:** атомарная валидация sudoers (`visudo -cf`), безопасный `getent passwd`, устранение `noexec` с `/tmp` tmpfs, Loose `rp_filter = 2`, современный `KbdInteractiveAuthentication no`, очистка скачанных архивов Go

### Mini PC v2.0.0 - 2026-09-04
- **Debian Backports kernel:** замена XanMod на официальный `bookworm-backports` (amd64)
- **Fish + Starship:** переход на Fish shell с пресетом `nerd-font-symbols` и гибридным запуском через `~/.bashrc`
- **Fail2Ban:** интеграция `python3-systemd` бэкенда
- **Security Audit 2026:** атомарная валидация sudoers (`visudo -cf`), устранение `noexec` с `/tmp`, Loose `rp_filter = 2`, отключение устаревшего NTLMv1 в Samba (`server min protocol = SMB2`), безопасный `getent passwd`

### WSL2 v4.1.0 - 2026-09-04
- **Fish + Starship:** переход на Fish shell с пресетом `nerd-font-symbols` и гибридным запуском через `~/.bashrc`
- **WSL2 helpers в Fish:** нативные функции `explorer`, `cmd`, `powershell`, `wslperf`, `mkcd`
- **fnm интеграция:** хук `fnm env --use-on-cd --shell fish`
- **CUDA в Fish Shell:** автоматический экспорт `CUDA_HOME` и `LD_LIBRARY_PATH` в `config.fish`
- **Security Audit 2026:** атомарная валидация sudoers (`visudo -cf`), безопасное определение домашних каталогов (`getent passwd`) вместо `eval echo`, Loose `rp_filter = 2` для Docker и сетевых мостов

### WSL2 v4.0.0 - 2026-05-11
- **Опциональные dev toolchains:** Go и Node.js/fnm теперь выбираются отдельными пунктами меню
- **WSL CUDA safety:** GPU preflight предупреждает, но не роняет весь скрипт; широкий `cuda` metapackage не ставится
- **Shared helpers:** WSL config, Docker deb822 и unattended-upgrades рендерятся через общий `lib/common.sh`
- **Gum TUI:** `gum`-style prompts как в `arch-linux-installer.sh`; без автоматического blue-screen `dialog`/`whiptail`

### Debian Upgrade v2.0.3 - 2026-04-03
- **Новый скрипт обновления:** Debian 11/12 → Debian 13 (trixie)
- **Двухшаговый маршрут:** `bullseye → bookworm → trixie` с явным предупреждением перед продолжением без ребута
- **deb822-источники:** запись официальных APT sources в современном формате
- **Проверки безопасности:** диск, `dpkg --audit`, hold-пакеты, pinning, сторонние репозитории
- **Бэкап и логирование:** сохранение состояния в `/root/upgrade-backup-*` и `/var/log/debian-upgrade/`
- **SSH/firewall safety:** сохранение `/etc/ssh`, `authorized_keys`, firewall-конфигов и защита пакетов от `autoremove`
- **cloud image guidance:** notes про serial console / backup restore и про то, что `networking.service` проблемы могут быть VM-specific

### VPS v2.3.0 - 2026-02-04
- **Debian 12/13 support**
- **Валидация username** с retry при ошибке (числовой, пустой, неверные символы)
- **Удалены дубликаты** функций (check_dialog)
- **Zsh Ultra-Fast** - fnm auto-switching, VPN-оптимизация

### Mini PC v1.2.0 - 2026-02-04
- **Debian 12/13 support**
- **Валидация username** с retry при ошибке
- **Media Server Pro** - 32MB буферы, оптимизация для Plex/Jellyfin
- **Умный Swap** - 4GB для 16GB RAM

### WSL2 v3.0.0 - 2026-02-03
- **Debian 12/13 support:** bookworm и trixie
- **CUDA официальный метод:** `cuda-keyring_1.1-1_all.deb` с dynamic distro path
- **contrib репозиторий:** автоматическое включение
- **System info fallback:** `fastfetch -> neofetch -> skip`
- **Удалено:** `apt-transport-https` (устарел, встроен в apt)

### WSL2 v2.2.0 - 2025-12-12
- **Zsh Ultra-Fast** - терминал загружается на 70-90% быстрее
- **ML/AI Optimization** - Transparent Huge Pages, 64MB буферы
- **Агрессивный I/O** - NVMe: 2048 requests, 1024KB read-ahead

### WSL2 v2.1.2 - 2025-11-20
- WSL монтирование изменено: `/c/` → `/mnt/c/` (стандарт WSL)

### WSL2 v2.1.0 - 2025-11-19
- **fnm** - единый Node manager для текущих скриптов
- **VSCode Terminal fix** - для Remote SSH/Tunnels
- **npm без sudo** - fnm в user-local окружении

### WSL2 v2.0.0
- **Go установка** - последняя версия с SHA256 верификацией
- **Node.js + fnm** - LTS версия
- Создан WSL2 скрипт с Zsh + Starship
- NVIDIA Container Toolkit + CUDA поддержка

[Не выпущено]: https://github.com/snaplyze/optimize-debian/compare/v2026.12.29...main
[v2026.12.29]: https://github.com/snaplyze/optimize-debian/releases/tag/v2026.12.29
[v2026.10.21.1]: https://github.com/snaplyze/optimize-debian/releases/tag/v2026.10.21.1
[v2026.10.21]: https://github.com/snaplyze/optimize-debian/releases/tag/v2026.10.21

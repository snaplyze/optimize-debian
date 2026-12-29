# Repository Guidelines

## Сведения о проекте

- Назначение: Bash-скрипты настройки Debian 12/13 под VPS, универсальный VPN-хост, мини-ПК Intel N5095 и WSL2 и обновления Debian 11/12 до 13; Debian 11 достиг EOL 2026-08-31, `upgrade-to-debian13.sh` принимает `archive.debian.org`, отключает `bullseye-security` с предупреждением и сохраняет маршрут 11→12→13; все `optimize_*.sh` настраивают общий терминальный профиль Noctalia LightGray (Fish + Starship, JetBrainsMono Nerd Font, конфиги kitty/fontconfig/atuin, в универсальном хосте по флагу `--terminal`). Пользователи — администраторы, которые запускают скрипт от root на целевой машине, обычно как `bash <(curl -fsSL https://raw.githubusercontent.com/snaplyze/optimize-debian/main/<script>.sh)`.
- `main` — это релиз: README и `docs/` запускают скрипты прямо из `main`, поэтому слитое туда сразу получают пользователи. Закрепленные выпуски — теги `vГГГГ.ММ.ДД` с GitHub Release (раздел «Версии и выпуски» в README).
- Каждый `optimize_*.sh` обязан работать одним файлом: `lib/*.sh` подключается, только если читается в `$SCRIPT_DIR/lib`, иначе работают встроенные копии нужных скрипту функций (группами под `if ! declare -F` между маркерами `# >>> embedded lib functions` и `# <<< embedded lib functions`). Встроенные копии генерирует `python3 scripts/sync_embedded.py`; после изменения `lib/` запусти его и `python3 scripts/sync_embedded.py --check`. Сгенерированные блоки руками не правь; копии сверяют с `lib/` генератор и тест `tests/test_embedded_copies.sh`. `upgrade-to-debian13.sh` от `lib/` не зависит.
- Скрипты меняют ядро, пользователей, sudoers, SSH, firewall и sysctl: на рабочей станции не запускай их ни от root, ни через sudo; запуск от root — только на одноразовой Debian-машине. `--help` у всех пяти скриптов работает без root и ничего не меняет; у `optimize_vps_universal.sh` также есть `--version`. `optimize_vps.sh`, `optimize_mini_pc.sh` и `optimize_wsl2.sh` других аргументов не принимают (неизвестный аргумент — код 2), а их шаги идут из `optimize_main`, вызванной последней строкой; `optimize_vps_universal.sh` принимает флаги (`--user`, `--profile`, `--allow`, `--docker`, `--swap-size-gb`, `--terminal`, `--yes` и другие), его шаги идут из `optimize_run_steps`, вызванной из `optimize_main` последней строки, поэтому оборванная загрузка ничего не исполняет.
- Быстрый сигнал (около 1 с): `bash -n <файл>` и `bash tests/<затронутый тест>.sh`. `bash -n a.sh b.sh` проверяет только `a.sh`: остальные файлы становятся аргументами.
- Полная проверка перед PR (около 10 с; проверено 2026-12-27 на bash 5.3; CI использует shellcheck 0.12.0), из корня репозитория и не от root, иначе `tests/test_root_privileges_check.sh` пропускается:
  - `bash -c 'for f in *.sh lib/*.sh tests/*.sh tests/lib/*.sh; do bash -n "$f" || exit 1; done'`
  - `shellcheck -- *.sh lib/*.sh tests/*.sh tests/lib/*.sh`
  - `python3 scripts/sync_embedded.py --check`
  - `bash -c 'for t in tests/*.sh; do bash "$t" || exit 1; done'`
  - `git diff --check origin/main`

  CI (`.github/workflows/ci.yml`) выполняет первые три проверки, `bash tests/test_release_preflight.sh` проверяет `--help` всех пяти скриптов и (с `--tag`) доступность URL выпуска. Пробелы в конце строк во всех текстовых файлах, ссылки и якоря Markdown и версии скриптов в таблице README проверяют тесты (`tests/test_repository_hygiene.sh`, `tests/test_docs_links.sh`). Временные файлы тестов — только через `mktemp` с удалением: фиксированный путь в общем `/tmp` у раннера под другим пользователем не записывается (`fs.protected_regular`), и тест проходит ложно.
- Трекер: GitHub Issues и вехи репозитория `snaplyze/optimize-debian` (`https://github.com/snaplyze/optimize-debian/issues`) — единственный источник задач, аудитов, идей, гипотез, матриц и хода работ. Локальные планы, аудиты, TODO и журналы в репозитории не создаются: в `docs/` и корне остаются вечные структурные документы (руководства, `docs/README.md`, `docs/ARCHITECTURE.md`, `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, шаблоны). Завершенное остается историей в Git; базовый SHA миграции 2026-12-26 — `72880e0c56a4b3037eb5dc67e54d3c7bb09d76d5` (`git show <sha>:docs/plan.md` — архив старого плана).
- Задаче трекера: ID/номер, веха, тип, приоритет P0–P3 (P0 — критично, P1 — высокий ущерб, P2 — обычное, P3 — низкий риск), источник, доказательство, границы, приемка, зависимости (`blocked-by`/`blocking` или строкой в теле); идеи и гипотезы не запускаются автоисполнением, `BLOCKED` указывает условие разблокировки. Перед созданием проверь открытые и закрытые issues, дубли не создавай. Метки — только 10 существующих: `accessibility`, `bug`, `documentation`, `duplicate`, `enhancement`, `good first issue`, `help wanted`, `invalid`, `question`, `wontfix`; без решения владельца набор не расширяется, а тип и приоритет, для которых метки нет, пишутся в теле задачи.
- Возможности трекера (обнаружено 2026-12-27 через API): подзадачи (`issues/<n>/sub_issues`), нативные зависимости (`issues/<n>/dependencies/blocked_by`) и типы issue `Task`, `Bug`, `Feature` доступны. Автоматизации трекера нет: единственный workflow — `ci.yml`, поэтому вехи закрывай и метки меняй вручную (формы issue сами ставят только `bug` или `enhancement`), а issue автоматически закрывает только слияние PR с `Closes #<n>`. Dependabot (оповещения и обновления) и Discussions выключены: обновления зависимостей и обсуждения ведутся через issues.
- CI (обнаружено, 2026-12-27): self-hosted `ci-linux` (GARM, Linux x86_64, эфемерные раннеры: между заданиями API репозитория их не показывает или показывает `offline`), hosted — `ubuntu-latest`. Единственный workflow — `.github/workflows/ci.yml`, задание `checks`: на раннере нет shellcheck и actionlint, CI ставит релизы, закрепленные по SHA-256 в `.github/shellcheck.txt` и `.github/actionlint.txt`, запускает Lint и Tests параллельно, требует инструменты preflight и падает при SKIP; `actions/checkout` закреплен по SHA. Организации нет.
- CI (владелец): self-hosted для подходящих заданий — задания, подходящие по меткам, ОС, архитектуре и возможностям, идут на self-hosted, остальные на hosted; подходящее задание на hosted — дефект для исправления. Раннер — по образцу `snaplyze/nucrix`; доверенные запуски идут на self-hosted с меткой `ci-linux` (`runs-on` в `ci.yml`). Репозиторий публичный: `runs-on` задания `checks` в `ci.yml` направляет на self-hosted только push владельца и PR владельца из этого же репозитория; любой другой источник получает задание на hosted-раннере, и его первый шаг падает до checkout — недоверенный код не проверяется и не исполняется, а `checks` красная, а не пропущенная. Но PR из форка исполняет свой `ci.yml` и может это условие убрать. Граница для форков — настройка репозитория «одобрение запусков для всех внешних участников» (включена владельцем 2026-10-20); запуск из форка не одобряй. Закрепление действий по SHA и список разрешенных действий GitHub здесь не проверяет (решение владельца) — следи за ними в `ci.yml` сам. Действия закрепляй по SHA коммита, инструменты — релизом с SHA-256 в `.github/<tool>.txt`.
- Защита (владелец поручил, настроено 2026-10-21): ruleset `main` на ветке по умолчанию — только через PR (0 одобрений, rebase или squash), обязательная `checks` от приложения GitHub Actions (integration 15368) на актуальной ветке, линейная история, запрет force push и удаления, без обхода. Теги `v*` защищены ruleset от удаления и переноса, выпуски неизменяемы (immutable releases). Если раннер недоступен, слияния ждут его: ruleset и защиту не отключай — это решение владельца. Новый тег или выпуск — только по поручению владельца: тег на коммите `main` с зеленой `checks`, `gh release create <тег> --target <sha> --notes-file <файл>`.
- Оркестрация (обнаружено, 2026-12-27): встроенные подагенты клиентов — Claude Code (Explore, Plan, general-purpose), OpenCode (Explore, General), Antigravity CLI (`invoke_subagent`); в проекте ролей и настроек нет, пользовательские навыки владельца другим участникам недоступны.
- Оркестрация (владелец): разрешена — используй доступных подагентов своей среды, без них работай сам.
- Доступ (обнаружено, 2026-12-27): в проекте и управляемых настройках правил доступа нет — режим задают пользовательские настройки участника; секреты: настройками проекта чтение не ограничено.
- Доступ (владелец): широкий неинтерактивный доступ, включая чтение секретов; задается в пользовательских настройках клиента, а не в проекте.

## Autonomous Local Execution

- Local repository code, config, and documentation edits are pre-authorized when they advance the user's stated goal. Do not ask whether you may edit; inspect, modify, test, and iterate until the goal is achieved.
- Keep safety boundaries for destructive/irreversible actions, credentials/payment/production/external side effects, and material scope changes; otherwise choose the implementation path yourself and report evidence.

## Project Structure & Module Organization
This repository is a Bash toolkit for Debian provisioning and upgrades. The main entry points live at the repo root:

| Script | Target | Supported source OS |
|---|---|---|
| `optimize_vps.sh` | VPS (1–4 GB RAM, 10G VPN workloads, Debian Backports kernel, Noctalia LightGray terminal with Fish + Starship, Go, Node.js/fnm, Docker) | Debian 12 and 13 |
| `optimize_vps_universal.sh` | Universal VPN host baseline (adaptive sysctl, nftables with port presets, adaptive swap for RAM <= 2 GiB, optional Docker/Backports kernel, Fail2Ban, unattended-upgrades, opt-in `--terminal` Noctalia LightGray profile) | Debian 12 and 13 |
| `optimize_mini_pc.sh` | Intel N5095 home/media server (Debian Backports kernel, QuickSync, Samba, Noctalia LightGray terminal with Fish + Starship, Docker) | Debian 12 and 13 |
| `optimize_wsl2.sh` | WSL2 (systemd, Noctalia LightGray terminal with Fish + Starship, NVIDIA/CUDA, ML tuning, dev stack) | Debian 12 and 13 |
| `upgrade-to-debian13.sh` | Guided upgrade of any server Debian installation to 13 with SSH safety checks and backups (Debian 11 is EOL since 2026-08-31: `archive.debian.org` accepted, `bullseye-security` disabled after warning, 11 -> 12 -> 13 path kept) | Debian 11 (EOL) or 12 only |

The four `optimize_*.sh` scripts enforce Debian 12 or 13 at startup and exit immediately on any other version.

- `lib/common.sh`: deb822 rendering, WSL config, username validation, unattended-upgrades templates, secure user home resolution (`common_user_home`), atomic sudoers validation (`common_safe_write_sudoers`), APT helpers (`common_apt_get`, `common_safe_install`, APT source enrichment), time sync, verified third-party downloads (`common_fetch_pinned` and the pins in `common_pinned_download`, including JetBrainsMono Nerd Font 3.5.1), Noctalia LightGray terminal profile (`common_render_starship_config`, `common_render_kitty_config`, `common_render_kitty_theme`, `common_render_fontconfig`, `common_render_atuin_config`, `common_setup_terminal_profile`, `common_write_user_config`), Fish and Bash configs (`common_setup_fish`, `common_setup_bashrc`), Nerd Font/tools installers (`common_install_nerd_font`, `common_install_terminal_tools`), SSH hardening checks (`common_sshd_effective_mismatches`).
- `lib/tui.sh`: Charmbracelet `gum` installer, backend detection, and modal helpers.
- `scripts/sync_embedded.py`: генератор встроенных копий `lib/` в четырех `optimize_*.sh`; `--check` проверяет актуальность без изменения файлов.
- `tests/`: automated Bash test suite covering hygiene, distro support, TUI, upgrade logic, and profile contracts.
- `README.md`: top-level usage, quickstart, and feature matrix; `CHANGELOG.md`: releases and script version history (Keep a Changelog, section `[Не выпущено]` for merged but unreleased changes).
- `docs/`: per-environment guides (`README_VPS.md`, `README_VPS_UNIVERSAL.md`, `README_MINI_PC.md`, `README_WSL2.md`, `README_UPGRADE.md`), the index `docs/README.md`, `docs/ARCHITECTURE.md` (repository internals for contributors), images in `docs/assets/` (README banner, social preview).
- Community files: `LICENSE` (MIT), `SECURITY.md` (private vulnerability reports through GitHub), `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, issue forms in `.github/ISSUE_TEMPLATE/`, `.github/pull_request_template.md`, `.editorconfig`.

This project does not build artifacts. Runtime logs are written on target machines under `/var/log/` and must never be committed.

## Coding Style & Naming Conventions
Use Bash consistently. Match the style of the file being edited:

- `optimize_vps.sh` / `optimize_mini_pc.sh` / `optimize_wsl2.sh`: `#!/bin/bash`, `set -Eeuo pipefail`, output helpers `log`, `warn`, `error`, `info`, `progress`, `section`.
- `optimize_vps_universal.sh`: `#!/usr/bin/env bash`, `set -Eeuo pipefail`, unified clean output helpers, no TUI: flags and `--yes`.
- `upgrade-to-debian13.sh`: `#!/usr/bin/env bash`, `set -euo pipefail`, minimal output helpers `log`, `warn`, `err`.
- Prefer `#!/usr/bin/env bash` and `set -euo pipefail` in new or heavily refactored scripts unless the file already follows a different established pattern.
- 4-space indentation inside functions and conditionals.
- Lowercase function names such as `wait_for_dpkg_lock`.
- Uppercase variable names for globals and constants such as `LOG_FILE` and `SCRIPT_VERSION`.
- Keep user-facing output explicit and operational; preserve the existing output helpers where present.

Match existing filenames: lowercase, underscore-separated, environment-specific, for example `optimize_wsl2.sh`.

## Key Patterns

- **Logging**: Scripts tee stdout/stderr to a log file at runtime (`/var/log/vps_optimization.log`, `/var/log/debian-upgrade/upgrade-<TS>.log`).
- **Backup before destructive steps**: `upgrade-to-debian13.sh` snapshots APT, SSH, and firewall state to `/root/upgrade-backup-<TS>/` before every major step.
- **SSH safety**: The upgrade script validates `sshd` and port listening after each major Debian version step. Do not remove or bypass these checks.
- **Username validation**: `optimize_vps.sh` and `optimize_mini_pc.sh` include retry loops for username input — preserve this pattern when modifying user-creation logic.
- **Debian Backports kernel**: VPS, mini-PC, and universal host scripts configure `bookworm-backports` on Debian 12 to install the latest official Debian LTS kernel (`linux-image-${ARCH}`, `linux-headers-${ARCH}`); the universal host does this only with `--kernel-backports`. Debian 13 uses its modern mainline kernel.
- **Noctalia LightGray terminal profile**: VPS, mini-PC, and WSL2 scripts configure Fish + Starship (`palette = "noctalia"`, `add_newline = false`, static config without `starship preset`), JetBrainsMono Nerd Font 3.5.1 (`/usr/local/share/fonts/JetBrainsMonoNerd`), `~/.config/kitty/kitty.conf` + `themes/noctalia.conf`, `~/.config/fontconfig/fonts.conf`, `~/.config/atuin/config.toml`, and optional CLI helpers (`zoxide`, `direnv`, `duf`; on Debian 13 also `eza`, `git-delta`, `lazygit`, `atuin`). User default shell in `/etc/passwd` remains `/bin/bash` for non-interactive POSIX compatibility; interactive sessions auto-switch to Fish via `~/.bashrc`. The universal host enables the same profile only with `--terminal`; without it there is no Fish, Starship, Go, or Node.js stack. Mini PC and WSL2 only apply the profile when `INSTALL_FISH` is enabled.
- **SSH hardening drop-ins**: sshd keeps the first value it reads and loads `/etc/ssh/sshd_config.d/*.conf` in name order, so hardening goes to a `00-*.conf` drop-in and is confirmed with `common_sshd_effective_mismatches` (`sshd -T`) after `sshd -t` and before the restart; on a mismatch the drop-in is reverted and sshd is not restarted.
- **Atomic Sudoers Validation**: Any changes to `/etc/sudoers.d/*` must use `common_safe_write_sudoers` (or its embedded fallback) to validate syntax via `visudo -cf` on a temporary file before moving it into place; on error the temporary file is removed and the previous file stays unchanged.
- **Atomic terminal configs with backups**: Terminal profile files are written with `common_write_user_config` (temporary file in the destination directory, then `mv -T`); foreign files are copied to `<file>.backup.<time>.<suffix>` preserving owner/mode, identical files are left untouched, and symlinks are replaced rather than followed.
- **Reverse Path Filtering**: All optimize scripts configure Loose `rp_filter = 2` (`net.ipv4.conf.all.rp_filter = 2` and `default.rp_filter = 2`) to ensure proper asymmetric packet routing for WireGuard, OpenVPN, and Docker bridge interfaces.
- **Firewall of the universal host**: only nftables, validated with `nft -c -f` before `/etc/nftables.conf` is replaced; only table `inet vps_universal` is managed, input policy is `drop`, profiles add ports/ESP/forwarding only, and UFW/`iptables-legacy` are not used. Preflight rejects SSH port changes under `ssh.socket` or a conflicting `ListenAddress`; listener presence is checked after restart and a firewall failure reverts the SSH drop-in.
- **Debian 11 EOL/archive mode**: `upgrade-to-debian13.sh` accepts `archive.debian.org` as an official host, warns that Debian 11 reached EOL on 2026-08-31 with no security updates, removes official `bullseye-security` entries before the first `apt-get update`, and keeps the 11 -> 12 -> 13 route.
- **Test helpers**: shared Bash helpers live in `tests/lib/` and are included in syntax/shellcheck globs; CI fails on a `SKIP:` from any test.
- **CUDA**: `optimize_wsl2.sh` uses the official NVIDIA `cuda-keyring` method targeting the detected Debian version (`debian12` or `debian13` for amd64). Do not install broad `cuda` metapackages in WSL.

## Testing Guidelines
There is no automated coverage gate. Minimum validation for every change:

- Run `bash -n` on the edited script.
- Run `shellcheck` on the edited script.
- Exercise the changed code path in the correct target environment: VPS, Mini PC, WSL2, or a Debian upgrade lab. Prefer a VM, VPS snapshot, or fresh WSL2 instance, for example `chmod +x ./optimize_wsl2.sh && sudo ./optimize_wsl2.sh` on a disposable Debian 12/13 environment.
- For upgrade logic, validate on disposable Debian 11/12 systems and confirm backup/log paths such as `/root/upgrade-backup-*` and `/var/log/debian-upgrade/`.
- Одноразовые Debian-контейнеры и ВМ разрешены для живых проверок, если среда их предоставляет (Docker/Podman, libvirt/QEMU): Debian 12/13 для `optimize_*.sh` и Debian 11/12 для `upgrade-to-debian13.sh`. Используй уникальные имена, не трогай существующие контейнеры и ВМ пользователя, запускай скрипты от root только внутри одноразовой цели и после тестирования удаляй все созданные контейнеры, ВМ, диски, тома, образы и временные файлы; если удалить нельзя, явно зафиксируй это в отчете.

Document manual test notes when behavior depends on Debian 13, Docker, CUDA, kernel packages, SSH, or hardware-specific paths.

## Documentation Expectations
Documentation is part of the change. When behavior, supported OS versions, prerequisites, or safety limits change:

- update `README.md` (feature matrix and version table)
- update the relevant file under `docs/`
- update `docs/README_UPGRADE.md` when upgrade flow or supported Debian versions change
- add a line to `## [Не выпущено]` in `CHANGELOG.md`

Keep command examples copy-pasteable and keep version references aligned across files: a changed `SCRIPT_VERSION` goes to the README table «Какой скрипт выбрать» (checked by `tests/test_repository_hygiene.sh`). Guides keep the common section headings («Быстрый старт», «Параметры запуска», «Что делает скрипт», «Файлы, которые пишет скрипт», «Проверка после запуска», «Повторный запуск и откат», «Решение проблем»); headings carry no emoji, so their anchors stay predictable, and `tests/test_docs_links.sh` fails on a broken relative link or anchor. Documentation is written in Russian without «ё», like `docs/README.md`.

## Commit & Pull Request Guidelines
Use Conventional Commit prefixes (`feat:` new capabilities, `fix:` bug fixes, `docs:` README and guide updates) with concise imperative wording and the affected script named in the subject:

```
feat: add swap tuning to optimize_mini_pc.sh
fix: remove redundant fi in upgrade-to-debian13.sh
docs: update CUDA install notes in README_WSL2.md
```

PRs should include purpose, affected script(s), target environment, manual validation performed, and rollback or safety notes (`.github/pull_request_template.md`). Terminal screenshots are optional; command output snippets are usually more useful.

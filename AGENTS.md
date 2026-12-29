# AGENTS.md — provider-neutral operating rules

Repository: `Kryptas531/IPAD_BLUETOOTH_MIRACLE` (iPad → BLE HID → Windows controller).
Single canonical spec: `SPEC.md` (versioned by Git SHA only). Git history is the archive —
no parallel roadmap/architecture/P2/layout docs.

## Read order
1. `AGENTS.md` → 2. `SPEC.md` → 3. `OWNER_CANON` (`INDEX.md`, `ROUTING.md`) →
4. directly relevant code and repository state.

## Rules
- Current Git + current `SPEC.md` beat old summaries and old docs.
- Inspect code/diff/CI before claiming status. CI does not prove physical behavior.
- No scope expansion without a preceding SPEC commit (e.g. `spec(game): define gyro aim behavior`,
  then implementation commits referencing that spec SHA). Pure fixes restoring already-specified
  behavior do not require a spec commit.
- Minimal diffs; reuse existing code; no rewriting working code for style; no new dependencies or
  abstractions without a concrete need.
- Protected BLE/HOGP code requires an explicit technical reason and focused review:
  `BTRemote/LowEnergy/`, `BTRemote/Classic/`, `BTRemote/HIDInput.swift`, `BTRemote/LowEnergy/HIDReports.swift`.
- Do not continue superlatency work (PARKED, see `SPEC.md` §11) without a separate owner decision.
- Never commit credentials, downloaded IPA/ZIPs, SideStore data, probes (`rawprobe/`), temp
  folders, or unrelated scratch.
- Never silently fix unrelated findings.

## Roles
- Follow model and agent routing in `OWNER_CANON/ROUTING.md`.
- Do not mix orchestrator/coordinator sessions with unrelated product edits in dirty trees.

## Merge authorization
- Standard flow: verify changes in a feature branch, pass checks/review, and open a PR (never push feature work directly to `main`).
- Repo override: this repository's strict PR-only rule overrides the generic small-edit direct-to-`main` allowance in the synced canon block below.
- After merge, local `main` updates by fast-forward only.

## Git workflow
1. fetch + preflight (never assume local `main == origin/main`; if diverged → STOP and report) →
2. branch from verified `origin/main` → 3. if contract/scope changes: SPEC commit first →
4. implementation in small commits → 5. verification → 6. push branch → 7. open PR →
8. independent reviewer reviews committed exact HEAD → 9. reviewer returns PASS /
CHANGES REQUIRED → 10. builder fixes concrete findings when required →
11. delivery follows the active mode:
   - follow the active PR merge mode above →
12. after merge, local `main` updates by fast-forward only.

Do not push feature work directly to `main`. No `reset --hard`, `git clean -fd`, force-push, or
published-history rewrites. Do not delete or commit unknown local scratch.

## Commit naming
`type(scope): concrete outcome` — allowed types: `spec`, `feat`, `fix`, `test`, `docs`, `refactor`,
`chore`, `ci`. One concern per commit. Good: `fix(keyboard): restore sticky modifier behavior`,
`docs(readme): explain project goal and upstream origin`. Bad: `update`, `changes`, `fix stuff`,
`p2`, `final`, `try again`.

## PR format
Title follows the commit naming rule. Body (short and factual):

```text
SPEC:
BASE:
GOAL:

CHANGED:
VERIFIED:
PHYSICAL TEST:
RISKS:
```

## Task checkpoint
Git state and `SPEC.md` are the canonical source of truth; temporary provider-specific checkpoints do not override repository state.

<!-- BEGIN canon:git-workflow (source: canon/git-workflow.md, do not edit here) -->
# Canonical Git Workflow (GitHub & GitLab)

> Единый стандарт работы с git-репозиториями на `jarvis-v2`, `asus` и `huawei`.

**Исключение из общих шагов 1 и 7: только kso-k2 (Shine), до отмены владельцем.** Все обращения к GitLab, включая чтение и синхронизацию, выполняются только через `huawei-corp`. Правки, проверки и коммиты — на Jarvis; вход в GitLab на Jarvis не требуется. На Huawei: `git fetch ssh://jarvis/home/agent/repos/<repo> <branch>`, затем push `FETCH_HEAD` в feature-ветку и MR к проверенной базе. Сверить SHA коммита, удалённой ветки и головы MR.

1. **Перед началом работы**
   - Выполни `git fetch --all --prune` и `git pull --rebase` на дефолтной ветке (`main` / `master`).
   - Никогда не начинай изменения на устаревшем (stale) дереве или при расхождении с `origin`.

2. **Ветвление и PR / MR**
   - Базовая точка — актуальная дефолтная ветка (`main`).
   - Небольшие безопасные правки допускается коммитить прямо в `main` после `pull --rebase`, затем сразу `git push`.
   - Крупные или рискованные изменения выносятся от свежего `main` в ветку `<type>/<short-name>-<KEY>` при наличии Jira-ключа (`feat/<short-name>-<KEY>`, `fix/<short-name>-<KEY>`, `chore/<short-name>-<KEY>`, например `feat/k2-odbc-query-DWH-1379`, `fix/register-labels-heatmap-DWH-1378`) или `<type>/<short-name>` без ключа (например `chore/agents-canon`).
   - Регулярно делай `git rebase main` в рабочей ветке. Для слияния открывай Pull Request (GitHub) или Merge Request (GitLab), используй squash-merge и удаляй ветку после merge.
   - Корпоративные GitLab-репозитории: любые изменения инструкций/кода идут строго через ветку и Merge Request, без прямого push в `main`.

3. **Коммиты, теги и защита веток**
   - Используй Conventional Commits (`feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`) и маленькие атомарные коммиты.
   - **Никогда не делай `git push --force` в `main`**; включай branch protection на `main`.
   - Для фиксации состояния и релизов ставь теги `checkpoint-YYYY-MM-DD` или semver (`vX.Y.Z`) и пушь теги (`git push --tags`).

4. **Секреты и `.gitignore`**
   - Исключай секреты, `.env`, ключи, кэши и runtime-состояние через `.gitignore`.
   - Никогда не коммить секреты, токены или учётные данные. Перед каждым `git push` выполняй проверку `gitleaks` или grep-скан по diff/дереву.

5. **Документация и завершение сессии**
   - Поддерживай `README.md` в актуальном состоянии (что это за репозиторий, как запустить, текущий статус).
   - Единый канонический файл инструкций для агентов — `AGENTS.md` (до 24 KB для `agy`): его нативно читают Antigravity (`agy`), Codex, OpenClaw и Claude (через `CLAUDE.md`, содержащий только `@AGENTS.md`), поэтому отдельный файл инструкций для `agy` не нужен.

6. **Clean exit (GitHub & GitLab)**
   - Чистое рабочее дерево (`git status` clean, без незакоммиченных изменений и untracked-хвостов).
   - В репозитории не оставлены `tmp`, отладочные файлы или выгрузки данных (`*.csv`, `*.xlsx`, `*.parquet`, дампы).
   - Смерженные ветки удалены, временные `worktree` убраны (`git worktree prune`).
   - `.gitignore` актуален и закрывает секреты, кеши, runtime-артефакты и данные.
   - `README.md` и `STATE.md` (где используется, включая `stories/<KEY>/STATE.md`) обновлены под фактическое состояние.
   - Перед push выполнен secrets scan; все коммиты и теги запушены в `origin` (`git push` / MR открыт и актуален).

7. **Доставка на Windows-ноды (`asus` и `huawei`) для Desktop-проверки**
   - Рабочий SoT агентов — `jarvis-v2` (`/home/agent/repos/<repo>`): здесь выполняются правки, офлайн-тесты, коммиты, `secrets-scan.sh`, `push` и MR. Удалённый SoT — GitLab (`gitlab.lime-shop.ru`) / GitHub.
   - Доставка кода на `asus` и `huawei` делается **строго через Git** (`git fetch` → `git worktree add` / `git checkout <SHA>` / `git pull --ff-only`), **никогда** копированием отдельных файлов поверх Git-репозитория. В `C:\WORK\SCRATCH\` передаются только gitignored артефакты (сырые выгрузки / offline-снимки данных).
   - Авторизация без PAT и без окон GCM: на `asus` GitLab (`gitlab.lime-shop.ru`) работает неинтерактивно по SSH через `url."git@gitlab.lime-shop.ru:".insteadOf "https://gitlab.lime-shop.ru/"`; на `huawei` ветки забираются напрямую с `jarvis-v2` по SSH (`git fetch ssh://jarvis/home/agent/repos/<repo> <branch>`).
<!-- END -->

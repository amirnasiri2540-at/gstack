#!/usr/bin/env bash
#
# AOS bootstrap — از صفر تا یک اجرای واقعی
#
#   bash aos/bootstrap.sh
#
# این اسکریپت idempotent است: هر بار که بزنی، فقط کارهای انجام‌نشده را انجام
# می‌دهد. اگر Node سالم باشد سراغش نمی‌رود، اگر کلید ست باشد دوباره نمی‌پرسد.
#
# گزینه‌ها:
#   --skip-node   مرحلهٔ Node را رد کن (خودت دستی نصب کرده‌ای)
#   --no-demo     تا تست‌ها برو، ولی دموی پولی را اجرا نکن
#   --yes         بدون پرسیدن، دمو را هم اجرا کن
#
# نکتهٔ هزینه: تا پیش از آخرین مرحله هیچ پولی خرج نمی‌شود. گرفتن لیست مدل‌ها
# رایگان است. فقط `npm run aos` مدل واقعی صدا می‌زند و سقفش ۱ دلار است.

set -euo pipefail

AOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$AOS_DIR/.env"

# AOS روی type stripping خود Node اجرا می‌شود، که از 22.18 به بعد بدون flag
# فعال است. این عدد از engines در package.json می‌آید، نه از حافظه.
MIN_MAJOR=22
MIN_MINOR=18
TARGET_NODE=24
NVM_FALLBACK_TAG=v0.40.3

SKIP_NODE=0
RUN_DEMO=ask

for arg in "$@"; do
  case "$arg" in
    --skip-node) SKIP_NODE=1 ;;
    --no-demo)   RUN_DEMO=no ;;
    --yes|-y)    RUN_DEMO=yes ;;
    --help|-h)   sed -n '2,20p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "گزینهٔ ناشناخته: $arg" >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1;36m[%s]\033[0m %s\n' "$1" "$2"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$1"; }
die()  { printf '\n  \033[31m✗ %s\033[0m\n\n' "$1" >&2; exit 1; }

# ──────────────────────────────────────────────────────────────────────────
step 1/5 "بررسی Node"

node_is_new_enough() {
  command -v node >/dev/null 2>&1 || return 1
  local v maj rest min
  v="$(node -v)"; v="${v#v}"
  maj="${v%%.*}"; rest="${v#*.}"; min="${rest%%.*}"
  [ "$maj" -gt "$MIN_MAJOR" ] && return 0
  [ "$maj" -eq "$MIN_MAJOR" ] && [ "$min" -ge "$MIN_MINOR" ] && return 0
  return 1
}

load_nvm() {
  export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
  [ -s "$NVM_DIR/nvm.sh" ] || return 1
  # nvm.sh به متغیرهای ست‌نشده دست می‌زند، پس set -u را موقتاً خاموش می‌کنیم.
  set +u
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh"
  set -u
}

if [ "$SKIP_NODE" = 1 ]; then
  warn "رد شد (--skip-node)"
elif node_is_new_enough; then
  ok "Node $(node -v) — به اندازهٔ کافی جدید است"
else
  current="$(command -v node >/dev/null 2>&1 && node -v || echo 'نصب نیست')"
  warn "Node فعلی: $current — حداقل لازم: v$MIN_MAJOR.$MIN_MINOR"

  if ! load_nvm; then
    echo "  nvm نصب نیست؛ نصبش می‌کنم (بدون sudo، فقط داخل \$HOME)"
    tag="$(curl -fsSL https://api.github.com/repos/nvm-sh/nvm/releases/latest 2>/dev/null \
            | grep -m1 '"tag_name"' | cut -d'"' -f4 || true)"
    [ -n "${tag:-}" ] || tag="$NVM_FALLBACK_TAG"
    echo "  نسخهٔ nvm: $tag"
    curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/${tag}/install.sh" | bash
    load_nvm || die "nvm نصب شد ولی بارگذاری نشد. یک ترمینال جدید باز کن و دوباره بزن."
  fi

  set +u
  nvm install "$TARGET_NODE"
  nvm alias default "$TARGET_NODE"
  nvm use "$TARGET_NODE"
  set -u

  node_is_new_enough || die "Node هنوز قدیمی است: $(node -v)"
  ok "Node $(node -v)"
  warn "این فقط در همین اسکریپت فعال است. برای ترمینال‌های بعدی یک ترمینال نو باز کن."
fi

# ──────────────────────────────────────────────────────────────────────────
step 2/5 "نصب وابستگی‌ها"

cd "$AOS_DIR"
npm install --no-audit --no-fund
ok "zod + js-yaml + dotenv نصب شدند"

# ──────────────────────────────────────────────────────────────────────────
step 3/5 "کلید روتر"

[ -f "$ENV_FILE" ] || cp "$AOS_DIR/.env.example" "$ENV_FILE"
chmod 600 "$ENV_FILE"

existing_key="$(grep -E '^AOS_ROUTER_API_KEY=' "$ENV_FILE" | cut -d= -f2- || true)"

if [ -n "$existing_key" ]; then
  ok "کلید از قبل در aos/.env هست (طول: ${#existing_key})"
else
  echo "  یک کلید بساز: https://openrouter.ai/keys"
  echo "  کلید جدا از کلید Goose بگیر تا هزینهٔ AOS را جدا ببینی و جدا باطلش کنی."
  echo
  # read -s یعنی کلید روی صفحه چاپ نمی‌شود.
  read -rsp "  کلید OpenRouter (یا Enter برای رد کردن): " key || true
  echo

  if [ -z "$key" ]; then
    warn "رد شد. بعداً خودت در aos/.env بگذارش."
  else
    case "$key" in
      sk-or-*) : ;;
      *) warn "با sk-or- شروع نمی‌شود — اگر روتر دیگری استفاده می‌کنی مشکلی نیست." ;;
    esac
    tmp="$(mktemp)"
    trap 'rm -f "$tmp"' EXIT
    # printf یک builtin است، پس کلید در خروجی ps دیده نمی‌شود.
    { grep -v '^AOS_ROUTER_API_KEY=' "$ENV_FILE" || true
      printf 'AOS_ROUTER_API_KEY=%s\n' "$key"; } > "$tmp"
    mv "$tmp" "$ENV_FILE"
    chmod 600 "$ENV_FILE"
    trap - EXIT
    ok "در aos/.env ذخیره شد (گیت‌ایگنور شده، کامیت نمی‌شود)"
  fi
fi

# ──────────────────────────────────────────────────────────────────────────
step 4/5 "گرفتن لیست زندهٔ مدل‌ها و اجرای تست‌ها"

# رایگان است: فقط GET روی /models و بعد تست‌های محلی.
npm run --silent setup
ok "config/routing.lock.yaml با اسلاگ‌های واقعی نوشته شد"

npm test
ok "تست‌ها سبز"

# ──────────────────────────────────────────────────────────────────────────
step 5/5 "اجرای واقعی"

if [ -z "$(grep -E '^AOS_ROUTER_API_KEY=' "$ENV_FILE" | cut -d= -f2- || true)" ]; then
  warn "بدون کلید نمی‌شود اجرا کرد. کلید را در aos/.env بگذار و دوباره این اسکریپت را بزن."
  exit 0
fi

if [ "$RUN_DEMO" = ask ]; then
  read -rp "  اجرای دمو با مدل‌های واقعی؟ سقف ۱ دلار، معمولاً چند سنت. [y/N] " ans || true
  case "${ans:-n}" in [yY]*) RUN_DEMO=yes ;; *) RUN_DEMO=no ;; esac
fi

if [ "$RUN_DEMO" != yes ]; then
  warn "رد شد. هر وقت خواستی:"
  echo "       cd $AOS_DIR && npm run aos -- \"ایده‌ات اینجا\""
  exit 0
fi

npm run aos -- "build a single-page tip calculator"

printf '\n\033[1;32m تمام.\033[0m خروجی‌ها در %s/runs/<id>/ هستند:\n' "$AOS_DIR"
echo "   artifacts/        چیزی که ساخته شد"
echo "   FOUNDER_BRIEF.md  یک صفحه برای تو"
echo "   cost.json         هزینهٔ هر نقش"
echo "   events.jsonl      ردّ کامل، قابل بازپخش با: npm run replay <id>"
echo

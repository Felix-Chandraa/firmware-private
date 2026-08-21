#!/usr/bin/env bash
# Automated secure builder for the custom ArduPilot WeActH743 project.
# Builds + provisions bootloader and builds ArduPlane. NEVER flashes hardware.

set -Eeuo pipefail
IFS=$'\n\t'
umask 077

REPO="${HOME}/ardupilot-param-lock"
BOARD="WeActH743"
PROFILE="validation"                  # validation | production
PUB1=""
PUB2=""
OUT_ROOT="project-notes/deployment-auto"
ALLOW_DIRTY=0
POC_KEY_HEX="5e02985175ac8f7dd82b05d8ee7e98837626bdd756a85e125a4b31658bd98889"
VALIDATION_KEY="${HOME}/.config/ardupilot-auth-test/gcs_auth_test_public_key.dat"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --repo PATH          ArduPilot worktree (default: $REPO)
  --board NAME         Board (default: $BOARD)
  --profile MODE       validation | production (default: $PROFILE)
  --public-key FILE    PUBLIC_KEYV1 key slot 0
  --public-key2 FILE   optional PUBLIC_KEYV1 key slot 1
  --out-root PATH      output root; relative = under repo
  --allow-dirty        permit tracked source changes (not for release)
  -h, --help           show help

Examples:
  $(basename "$0")
  $(basename "$0") --profile production --public-key /secure/gcs_prod_public.dat
  $(basename "$0") --profile production --public-key keyA.dat --public-key2 keyB.dat

Safety:
  * PRIVATE_KEYV1 input is rejected.
  * No flash / erase / option-byte operation is performed.
  * No git push is performed.
USAGE
}

die(){ echo "ERROR: $*" >&2; exit 1; }
step(){ echo; echo "================================================================"; echo "$*"; echo "================================================================"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --board) BOARD="$2"; shift 2 ;;
    --profile) PROFILE="$2"; shift 2 ;;
    --public-key) PUB1="$2"; shift 2 ;;
    --public-key2) PUB2="$2"; shift 2 ;;
    --out-root) OUT_ROOT="$2"; shift 2 ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ "$PROFILE" == validation || "$PROFILE" == production ]] || die "invalid --profile"
[[ -n "$PUB1" ]] || {
  [[ "$PROFILE" == validation ]] || die "production requires explicit --public-key"
  PUB1="$VALIDATION_KEY"
}

REPO="$(realpath -m "$REPO")"
PUB1="$(realpath -m "$PUB1")"
[[ -z "$PUB2" ]] || PUB2="$(realpath -m "$PUB2")"
if [[ "$OUT_ROOT" = /* ]]; then OUT="$(realpath -m "$OUT_ROOT")"; else OUT="$(realpath -m "$REPO/$OUT_ROOT")"; fi

step "0. PREFLIGHT"
[[ -x "$REPO/waf" ]] || die "waf not found in $REPO"
[[ -f "$PUB1" ]] || die "public key not found: $PUB1"
[[ -z "$PUB2" || -f "$PUB2" ]] || die "second public key not found: $PUB2"
cd "$REPO"

for f in \
  "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef.dat" \
  "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef-bl.dat" \
  "libraries/AP_CheckFirmware/AP_CheckFirmware.h" \
  "libraries/GCS_MAVLink/GCS_Common.cpp" \
  "libraries/GCS_MAVLink/GCS_config.h" \
  "Tools/AP_Bootloader/AP_Bootloader.cpp"; do
  [[ -f "$f" ]] || die "missing required source: $f"
done

python3 - "$PROFILE" "$POC_KEY_HEX" "$PUB1" ${PUB2:+"$PUB2"} <<'PY'
from pathlib import Path
import base64, sys
profile=sys.argv[1]
poc=bytes.fromhex(sys.argv[2])

def decode(p: Path):
    s=p.read_text().strip()
    if s.startswith("PRIVATE_KEYV1"):
        raise SystemExit(f"REFUSING PRIVATE KEY INPUT: {p}")
    pref="PUBLIC_KEYV1:"
    if not s.startswith(pref):
        raise SystemExit(f"Expected PUBLIC_KEYV1: {p}")
    body=s[len(pref):].strip(); k=None
    try: k=base64.b64decode(body, validate=True)
    except Exception: pass
    if k is None or len(k)!=32:
        try: k=bytes.fromhex(body)
        except ValueError: k=None
    if k is None or len(k)!=32:
        raise SystemExit(f"PUBLIC_KEYV1 must decode to 32 bytes: {p}")
    return k

keys=[]
for p in map(Path, sys.argv[3:]):
    k=decode(p); keys.append(k)
    if profile=="production" and k==poc:
        raise SystemExit(f"REFUSING development/hardware-validation PoC key in production profile: {p}")
if len(set(keys)) != len(keys):
    raise SystemExit("Duplicate public keys are not allowed")
print("PUBLIC_KEYV1 input: PASS")
if profile=="production": print("production PoC-key guard: PASS")
PY

BRANCH="$(git branch --show-current)"
HEAD="$(git rev-parse HEAD)"
SHORT="$(git rev-parse --short=10 HEAD)"
HEAD8="${HEAD:0:8}"
DIRTY="$(git status --porcelain=v1 --untracked-files=no)"
if [[ -n "$DIRTY" && "$ALLOW_DIRTY" -ne 1 ]]; then
  echo "$DIRTY"
  die "tracked worktree dirty; commit/revert or use --allow-dirty"
fi
[[ -z "$DIRTY" ]] || echo "WARNING: building dirty source (--allow-dirty)" >&2
[[ -z "$(git stash list)" ]] || echo "WARNING: git stash is not empty" >&2

# Release guards for the security architecture.
grep -q 'GCSAUTH1' libraries/AP_CheckFirmware/AP_CheckFirmware.h || die "GCSAUTH1 missing"
grep -q 'AP_GCS_AUTH_KEY_STORAGE_ENABLED' libraries/GCS_MAVLink/GCS_config.h || die "auth storage macro missing"
grep -q 'AP_EXTERNAL_PARAM_POLICY_ENABLED' "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef.dat" || die "external param policy missing"
grep -Eq 'AP_FILESYSTEM_PARAM_ENABLED[[:space:]]+0' "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef.dat" || die "filesystem param export not disabled"
grep -Eq 'AP_SCRIPTING_ENABLED[[:space:]]+0' "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef.dat" || die "scripting not disabled"

if git submodule status --recursive | grep -Eq '^[+-]'; then
  git submodule status --recursive
  die "submodules are not clean/initialized"
fi

BOARD_ID="$(awk '$1=="APJ_BOARD_ID"{print $2;exit}' "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef.dat")"
RESERVE_KB="$(awk '$1=="FLASH_RESERVE_START_KB"{print $2;exit}' "libraries/AP_HAL_ChibiOS/hwdef/$BOARD/hwdef.dat")"
[[ -n "$BOARD_ID" && -n "$RESERVE_KB" ]] || die "could not read board ID / flash reserve"
APP_BASE="$(python3 - "$RESERVE_KB" <<'PY'
import sys
print(f"0x{0x08000000+int(sys.argv[1])*1024:08X}")
PY
)"

echo "repo=$REPO"
echo "branch=$BRANCH"
echo "commit=$HEAD"
echo "board=$BOARD id=$BOARD_ID"
echo "application_base=$APP_BASE"
echo "profile=$PROFILE"

mkdir -p "$OUT"
STAMP="$(date +%Y%m%d-%H%M%S)"
NAME="${SHORT}-${PROFILE}-${STAMP}"
STAGE="$OUT/.staging-${NAME}-$$"
FINAL="$OUT/$NAME"
mkdir -p "$STAGE"
trap 'rc=$?; [[ $rc -eq 0 ]] || echo "FAILED; staging retained: $STAGE" >&2' EXIT

EXTRA="$STAGE/production-auth-extra.hwdef"
cat > "$EXTRA" <<'HWDEF'
define AP_GCS_AUTH_ENABLED 1
define AP_GCS_AUTH_KEY_STORAGE_ENABLED 1
define AP_GCS_AUTH_TEST_PUBLIC_KEY_ENABLED 0
define AP_GCS_AUTH_TEST_RNG_FALLBACK 0
HWDEF
cp "$EXTRA" "$STAGE/build-flags.hwdef"

step "1. CLEAN BUILD BOOTLOADER"
./waf configure --board="$BOARD" --bootloader --extra-hwdef="$EXTRA" 2>&1 | tee "$STAGE/build-bootloader.log"
./waf clean 2>&1 | tee -a "$STAGE/build-bootloader.log"
./waf bootloader 2>&1 | tee -a "$STAGE/build-bootloader.log"

mapfile -t BLC < <(find "build/$BOARD" -type f -name '*.bin' -print 2>/dev/null | grep -Ei 'bootloader|AP_Bootloader|_bl\.bin$' || true)
if [[ ${#BLC[@]} -ne 1 ]]; then
  printf 'candidate: %s\n' "${BLC[@]:-<none>}"
  find "build/$BOARD" -type f -name '*.bin' -print 2>/dev/null || true
  die "could not uniquely identify bootloader binary"
fi
BL_UN="$STAGE/${BOARD}_bootloader_unprovisioned.bin"
BL_PROV="$STAGE/${BOARD}_bootloader_provisioned.bin"
cp "${BLC[0]}" "$BL_UN"
sha256sum "$BL_UN"

step "2. VERIFY + PROVISION GCSAUTH1"
KEYS=("$PUB1"); [[ -z "$PUB2" ]] || KEYS+=("$PUB2")
python3 - "$BL_UN" "$BL_PROV" "${KEYS[@]}" <<'PY'
from pathlib import Path
import base64, sys
src,dst=Path(sys.argv[1]),Path(sys.argv[2])
keyfiles=[Path(x) for x in sys.argv[3:]]
MAGIC=b"GCSAUTH1"; SIZE=76

def key(p):
    s=p.read_text().strip()
    if s.startswith("PRIVATE_KEYV1"): raise SystemExit(f"REFUSING PRIVATE KEY: {p}")
    pref="PUBLIC_KEYV1:"
    if not s.startswith(pref): raise SystemExit(f"bad public key format: {p}")
    body=s[len(pref):].strip(); k=None
    try: k=base64.b64decode(body,validate=True)
    except Exception: pass
    if k is None or len(k)!=32:
        try: k=bytes.fromhex(body)
        except ValueError: k=None
    if k is None or len(k)!=32: raise SystemExit(f"public key must decode to 32 bytes: {p}")
    return k
keys=[key(p) for p in keyfiles]
if not 1 <= len(keys) <= 2: raise SystemExit("need 1 or 2 public keys")
if len(set(keys)) != len(keys): raise SystemExit("duplicate public keys")
data=bytearray(src.read_bytes())
pos=[]; s=0
while True:
    p=data.find(MAGIC,s)
    if p<0: break
    pos.append(p); s=p+1
if len(pos)!=1: raise SystemExit(f"expected one GCSAUTH1, found {len(pos)}")
p=pos[0]
if p+SIZE>len(data): raise SystemExit("descriptor truncated")
if data[p+8]!=1: raise SystemExit(f"unsupported descriptor version {data[p+8]}")
if data[p+9]!=0: raise SystemExit("unprovisioned key_count is not zero")
if data[p+10:p+12] != b"\0\0": raise SystemExit("reserved bytes non-zero")
if data[p+12:p+76] != bytes(64): raise SystemExit("unprovisioned key slots not zero")
data[p+9]=len(keys)
data[p+10:p+12]=b"\0\0"
data[p+12:p+44]=keys[0]
data[p+44:p+76]=keys[1] if len(keys)==2 else bytes(32)
dst.write_bytes(data)
out=dst.read_bytes()
if len(out)!=len(src.read_bytes()): raise SystemExit("binary size changed")
if out.count(MAGIC)!=1: raise SystemExit("descriptor count changed")
if out[p+8]!=1 or out[p+9]!=len(keys): raise SystemExit("provisioned descriptor invalid")
if out[p+10:p+12]!=b"\0\0": raise SystemExit("reserved invalid")
if out[p+12:p+44]!=keys[0]: raise SystemExit("slot0 mismatch")
if len(keys)==1 and out[p+44:p+76]!=bytes(32): raise SystemExit("unused slot1 not zero")
if len(keys)==2 and out[p+44:p+76]!=keys[1]: raise SystemExit("slot1 mismatch")
print(f"GCSAUTH1 offset=0x{p:X}")
print(f"version=1 key_count={len(keys)}")
print("GCSAUTH1 PROVISIONING: PASS")
PY
sha256sum "$BL_PROV"

python3 - "$BL_PROV" > "$STAGE/gcsauth1-info.txt" <<'PY'
from pathlib import Path
import sys
b=Path(sys.argv[1]).read_bytes(); m=b"GCSAUTH1"; p=b.find(m)
assert p>=0 and b.find(m,p+1)<0
print(f"magic=GCSAUTH1\noffset=0x{p:X}\nversion={b[p+8]}\nkey_count={b[p+9]}\nreserved={b[p+10:p+12].hex()}\nslot0_zero={b[p+12:p+44]==bytes(32)}\nslot1_zero={b[p+44:p+76]==bytes(32)}")
PY
cat "$STAGE/gcsauth1-info.txt"

step "3. CLEAN BUILD ARDUPLANE"
./waf configure --board="$BOARD" --extra-hwdef="$EXTRA" 2>&1 | tee "$STAGE/build-arduplane.log"
./waf clean 2>&1 | tee -a "$STAGE/build-arduplane.log"
./waf plane 2>&1 | tee -a "$STAGE/build-arduplane.log"

APJ_SRC="build/$BOARD/bin/arduplane.apj"
BIN_SRC="build/$BOARD/bin/arduplane.bin"
[[ -f "$APJ_SRC" && -f "$BIN_SRC" ]] || die "ArduPlane APJ/BIN output missing"
ELF_SRC=""
for f in "build/$BOARD/bin/arduplane.elf" "build/$BOARD/bin/arduplane"; do
  if [[ -f "$f" ]] && file "$f" | grep -q ELF; then ELF_SRC="$f"; break; fi
done
[[ -n "$ELF_SRC" ]] || die "ArduPlane ELF output missing"
cp "$APJ_SRC" "$STAGE/arduplane-production.apj"
cp "$BIN_SRC" "$STAGE/arduplane-production.bin"
cp "$ELF_SRC" "$STAGE/arduplane-production.elf"

step "4. VALIDATE APPLICATION"
HW="build/$BOARD/hwdef.h"
[[ -f "$HW" ]] || die "generated hwdef.h missing"
for spec in \
  'AP_GCS_AUTH_ENABLED 1' \
  'AP_GCS_AUTH_KEY_STORAGE_ENABLED 1' \
  'AP_GCS_AUTH_TEST_PUBLIC_KEY_ENABLED 0' \
  'AP_GCS_AUTH_TEST_RNG_FALLBACK 0' \
  'AP_EXTERNAL_PARAM_POLICY_ENABLED 1' \
  'AP_FILESYSTEM_PARAM_ENABLED 0' \
  'AP_SCRIPTING_ENABLED 0'; do
  macro="${spec% *}"; value="${spec##* }"
  grep -Eq "^#define[[:space:]]+$macro[[:space:]]+$value([UuLl]*)?([[:space:]]|$)" "$HW" || {
    grep -n "$macro" "$HW" || true
    die "required build flag missing: $macro=$value"
  }
done

python3 - "$STAGE/arduplane-production.apj" "$BOARD_ID" "$HEAD8" <<'PY'
from pathlib import Path
import json,sys
m=json.loads(Path(sys.argv[1]).read_text())
bid=int(m.get("board_id")); git=str(m.get("git_identity","")).lower(); size=int(m.get("image_size",0))
print(f"board_id={bid}\ngit_identity={git}\nimage_size={size}")
if bid!=int(sys.argv[2]): raise SystemExit("board_id mismatch")
if not git.startswith(sys.argv[3].lower()): raise SystemExit("git_identity mismatch")
if size<=0: raise SystemExit("invalid image_size")
print("APJ METADATA: PASS")
PY

python3 - "$STAGE/arduplane-production.bin" "$STAGE/arduplane-production.elf" "$POC_KEY_HEX" <<'PY'
from pathlib import Path
import sys
poc=bytes.fromhex(sys.argv[3]); hx=sys.argv[3].encode()
for fn in sys.argv[1:3]:
    b=Path(fn).read_bytes()
    if poc in b or hx in b: raise SystemExit(f"development PoC public key found in {fn}")
    if b"PRIVATE_KEYV1" in b: raise SystemExit(f"private-key marker found in {fn}")
print("PoC/private-key artifact scan: PASS")
PY

step "5. FREEZE DEPLOYMENT PACKAGE"
PUB1_SHA="$(sha256sum "$PUB1" | awk '{print $1}')"
PUB2_SHA="none"; [[ -z "$PUB2" ]] || PUB2_SHA="$(sha256sum "$PUB2" | awk '{print $1}')"
DESC_OFFSET="$(awk -F= '$1=="offset"{print $2}' "$STAGE/gcsauth1-info.txt")"
DESC_COUNT="$(awk -F= '$1=="key_count"{print $2}' "$STAGE/gcsauth1-info.txt")"

cat > "$STAGE/build-flags.txt" <<META
profile=$PROFILE
board=$BOARD
board_id=$BOARD_ID
source_branch=$BRANCH
source_commit=$HEAD
application_base=$APP_BASE
flash_reserve_start_kb=$RESERVE_KB
public_key_count=${#KEYS[@]}
public_key_1_file_sha256=$PUB1_SHA
public_key_2_file_sha256=$PUB2_SHA
AP_GCS_AUTH_ENABLED=1
AP_GCS_AUTH_KEY_STORAGE_ENABLED=1
AP_GCS_AUTH_TEST_PUBLIC_KEY_ENABLED=0
AP_GCS_AUTH_TEST_RNG_FALLBACK=0
AP_EXTERNAL_PARAM_POLICY_ENABLED=1
AP_FILESYSTEM_PARAM_ENABLED=0
AP_SCRIPTING_ENABLED=0
META

git submodule status --recursive > "$STAGE/git-submodules.txt"
git status --porcelain=v1 > "$STAGE/git-status.txt"
git diff --binary -- . > "$STAGE/source-working-tree.diff"

cat > "$STAGE/MANIFEST.txt" <<META
ArduPilot WeActH743 Secure Build
================================
profile=$PROFILE
source_branch=$BRANCH
source_commit=$HEAD
board=$BOARD
apj_board_id=$BOARD_ID
bootloader_base=0x08000000
application_base=$APP_BASE
GCSAUTH1_version=1
GCSAUTH1_offset_this_build=$DESC_OFFSET
GCSAUTH1_key_count=$DESC_COUNT
public_key_1_file_sha256=$PUB1_SHA
public_key_2_file_sha256=$PUB2_SHA
private_key_included=NO
hardware_flashing_performed=NO
option_bytes_written=NO
git_push_performed=NO

IMPORTANT:
- GCSAUTH1 offset is build-specific; never assume an old offset after an update.
- validation profile is NOT automatically a final production-key release.
- release promotion still requires the documented SITL/security + hardware regression.
META

if grep -R -a -q 'PRIVATE_KEYV1:' "$STAGE"; then die "private-key payload marker found in package"; fi
(
  cd "$STAGE"
  find . -maxdepth 1 -type f ! -name SHA256SUMS -printf '%f\n' | LC_ALL=C sort | xargs -r sha256sum
) > "$STAGE/SHA256SUMS"
(
  cd "$STAGE"
  sha256sum -c SHA256SUMS
)

mv "$STAGE" "$FINAL"
trap - EXIT

echo
echo "================================================================"
echo "SECURE BUILD: PASS"
echo "================================================================"
echo "commit : $HEAD"
echo "board  : $BOARD (ID $BOARD_ID)"
echo "profile: $PROFILE"
echo "output : $FINAL"
echo
echo "Artifacts:"
echo "  ${BOARD}_bootloader_unprovisioned.bin"
echo "  ${BOARD}_bootloader_provisioned.bin"
echo "  arduplane-production.apj"
echo "  arduplane-production.bin"
echo "  arduplane-production.elf"
echo "  MANIFEST.txt"
echo "  SHA256SUMS"
echo
echo "NO FLASH / ERASE / OPTION-BYTE WRITE WAS PERFORMED."
echo "NO PRIVATE KEY WAS READ."
echo "NO GIT PUSH WAS PERFORMED."

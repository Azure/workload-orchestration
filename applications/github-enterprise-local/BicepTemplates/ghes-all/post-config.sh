#!/usr/bin/env bash
# =============================================================================
# post-config.sh  -  GHES on Azure Local on-box post-configuration (Phase 2b).
#
# Runs ON the GitHub Enterprise Server appliance, as root, via the Azure Arc
# managed Run Command (Microsoft.HybridCompute/machines/runCommands). It drives
# the documented Manage API surface + native ghe-* CLI - the same surface the
# PowerShell toolkit uses - so no external bootstrap VM/SSH is required:
#
#   POST /manage/v1/config/init      multipart: license=@<file>, password=<mgmt>   -> 202
#   PUT  /manage/v1/config/settings  basic auth api_key:<mgmt>, JSON body          -> stage
#   ghe-config-apply                 on-box, root                                  -> apply
#
# Run Command provides non-secret settings, a Key Vault URI, and secret names
# as environment variables. Secret values are fetched on-box with the Arc
# managed identity and are never echoed.
#
# SCOPE (Option 1, validation): license + management-console password, core
# settings (hostname, subdomain isolation), two blocking config-apply passes,
# optional SSH public-key upload, cloud-init disable, an on-box endpoint
# self-verify (curl localhost) after the final apply, OPTIONAL LDAP auth-mode
# (auth_mode=ldap) when LDAP parameters are supplied, and OPTIONAL BYO TLS
# certificate (ghe-ssl-certificate-setup) when GHES_TLS_CERT_B64/KEY_B64 are set.
# NOT done here (kept MANUAL by decision): Active Directory objects and DNS
# records. Configure those out-of-band before this runs (the LDAP bind account
# and groups must already exist).
# =============================================================================
set -uo pipefail
umask 077

# ---- Required tools: fail before file creation or network/appliance calls ----
for required_command in curl jq; do
    command -v "$required_command" >/dev/null 2>&1 || {
        printf '[post-config] ERROR: required command not found: %s. No configuration performed.\n' "$required_command" >&2
        exit 1
    }
done
if [[ "${GHES_SKIP_APPLY:-false}" != [tT][rR][uU][eE] ||
      "${GHES_CONFIGURE_TLS:-false}" == [tT][rR][uU][eE] ]]; then
    command -v timeout >/dev/null 2>&1 || {
        printf '[post-config] ERROR: configuration applies or custom TLS require command: timeout. No configuration performed.\n' >&2
        exit 1
    }
    timeout --version 2>/dev/null | grep -q 'GNU coreutils' || {
        printf '[post-config] ERROR: configuration applies or custom TLS require GNU-compatible timeout. No configuration performed.\n' >&2
        exit 1
    }
fi
case "${GHES_CONFIGURE_TLS:-false}" in
    [tT][rR][uU][eE])
        command -v openssl >/dev/null 2>&1 || {
            printf '[post-config] ERROR: custom TLS requires command: openssl. No configuration performed.\n' >&2
            exit 1
        }
        ;;
esac
unset required_command

# ---- Inputs (environment variables from Run Command parameters) -------------
GHES_HOSTNAME="${GHES_HOSTNAME:-}"                       # required, e.g. githubenterpriselocal.<domain>
GHES_MGMT_PASSWORD=""                                  # fetched from Key Vault
GHES_LICENSE_B64=""                                    # joined from two Key Vault secrets
GHES_SUBDOMAIN_ISOLATION="${GHES_SUBDOMAIN_ISOLATION:-false}"
GHES_SIGNUP_ENABLED="${GHES_SIGNUP_ENABLED:-false}"
GHES_PUBLIC_PAGES="${GHES_PUBLIC_PAGES:-false}"
GHES_MANAGE_PORT="${GHES_MANAGE_PORT:-8443}"
GHES_APPLY_TIMEOUT_MIN="${GHES_APPLY_TIMEOUT_MIN:-120}"  # cap on ghe-config-apply
GHES_READY_TIMEOUT_MIN="${GHES_READY_TIMEOUT_MIN:-30}"   # wait for Manage API + initial apply
GHES_SKIP_APPLY="${GHES_SKIP_APPLY:-false}"              # stage settings only (no apply)
GHES_VERIFY="${GHES_VERIFY:-true}"                       # run on-box endpoint self-verify after apply
GHES_VERIFY_STRICT="${GHES_VERIFY_STRICT:-false}"        # make a failed self-verify fatal (default: warn only)
GHES_APPLY_POLL_SEC="${GHES_APPLY_POLL_SEC:-15}"         # log polling cadence while waiting for ghe-config-apply
GHES_APPLY_IDLE_TIMEOUT_SEC="${GHES_APPLY_IDLE_TIMEOUT_SEC:-600}" # max settle wait for no apply process
GHES_KEYVAULT_URI="${GHES_KEYVAULT_URI:-}"
GHES_LICENSE_PART1_SECRET_NAME="${GHES_LICENSE_PART1_SECRET_NAME:-}"
GHES_LICENSE_PART2_SECRET_NAME="${GHES_LICENSE_PART2_SECRET_NAME:-}"
GHES_MGMT_PASSWORD_SECRET_NAME="${GHES_MGMT_PASSWORD_SECRET_NAME:-}"
GHES_LDAP_BIND_PASSWORD_SECRET_NAME="${GHES_LDAP_BIND_PASSWORD_SECRET_NAME:-}"
GHES_TLS_CERT_SECRET_NAME="${GHES_TLS_CERT_SECRET_NAME:-}"
GHES_TLS_KEY_SECRET_NAME="${GHES_TLS_KEY_SECRET_NAME:-}"
GHES_TLS_CA_SECRET_NAME="${GHES_TLS_CA_SECRET_NAME:-}"
GHES_CONFIGURE_LDAP="${GHES_CONFIGURE_LDAP:-false}"
GHES_CONFIGURE_TLS="${GHES_CONFIGURE_TLS:-false}"
GHES_INSTALL_TLS_CA="${GHES_INSTALL_TLS_CA:-false}"

# Optional LDAP (auth_mode=ldap), configured on-box in the same settings PUT. Supply GHES_LDAP_HOST +
# base DN + bind DN/password + user groups to enable; leave GHES_LDAP_HOST empty to skip (LDAP then
# stays out-of-band / via the PowerShell Invoke-GhesLdapConfigurationViaRest cmdlet).
GHES_LDAP_HOST="${GHES_LDAP_HOST:-}"
GHES_LDAP_PORT="${GHES_LDAP_PORT:-}"
GHES_LDAP_BASE="${GHES_LDAP_BASE:-}"                     # base DN, e.g. DC=corp,DC=contoso,DC=com
GHES_LDAP_BIND_DN="${GHES_LDAP_BIND_DN:-}"
GHES_LDAP_BIND_PASSWORD=""                             # fetched only when LDAP is requested
GHES_LDAP_USER_GROUPS="${GHES_LDAP_USER_GROUPS:-}"       # comma-separated group names allowed to sign in
GHES_LDAP_ADMIN_GROUP="${GHES_LDAP_ADMIN_GROUP:-}"       # group whose members become site admins
GHES_LDAP_UID="${GHES_LDAP_UID:-sAMAccountName}"
GHES_LDAP_METHOD="${GHES_LDAP_METHOD:-SSL}"              # Plain or SSL

# Optional SSH public key upload to GHES Manage API (/manage/v1/access/ssh).
GHES_SSH_PUBLIC_KEY="${GHES_SSH_PUBLIC_KEY:-}"          # OpenSSH-format public key
GHES_SSH_PUBLIC_KEY_B64="${GHES_SSH_PUBLIC_KEY_B64:-}"  # base64(OpenSSH public key)

# Optional BYO TLS certificate for the appliance's HTTPS endpoint. Supply GHES_TLS_CERT_B64 +
# GHES_TLS_KEY_B64 (both base64 PEM) to replace the auto-generated self-signed cert with a real one
# via ghe-ssl-certificate-setup, staged before ghe-config-apply so the apply activates it. For
# subdomain isolation the cert must carry a *.<host> wildcard SAN. Leave GHES_TLS_CERT_B64 empty to
# keep the appliance's self-signed cert. GHES_TLS_CA_B64 optionally installs a trusted root/chain.
GHES_TLS_CERT_B64=""                                   # fetched only when TLS is requested
GHES_TLS_KEY_B64=""                                    # fetched only when TLS is requested
GHES_TLS_CA_B64=""                                     # fetched only when CA installation is requested
GHES_TLS_CERT_PATH="${GHES_TLS_CERT_PATH:-/etc/ssl/certs/ghe.crt}"
GHES_TLS_KEY_PATH="${GHES_TLS_KEY_PATH:-/etc/ssl/private/ghe.key}"

log()  { printf '%s [post-config] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die()  { log "ERROR: $*"; cleanup; exit 1; }
cleanup() {
    rm -f "${LIC_FILE:-}" "${PW_FILE:-}" "${INIT_OUT:-}" "${SETTINGS_OUT:-}" "${SSH_OUT:-}" \
        "${CERT_FILE:-}" "${KEY_FILE:-}" "${CA_FILE:-}" "${COMBINED_FILE:-}" \
        "${HIMDS_HEADERS:-}" "${TOKEN_OUT:-}" "${SECRET_OUT:-}" 2>/dev/null || true
    unset ACCESS_TOKEN HIMDS_CHALLENGE LICENSE_PART1 LICENSE_PART2 GHES_MGMT_PASSWORD GHES_LICENSE_B64 GHES_LDAP_BIND_PASSWORD GHES_TLS_CERT_B64 GHES_TLS_KEY_B64 GHES_TLS_CA_B64
}
trap cleanup EXIT

LIC_FILE="$(mktemp /tmp/ghes-license.XXXXXX.ghl)" || die "could not create license temporary file."
PW_FILE="$(mktemp /tmp/ghes-pw.XXXXXX)" || die "could not create management-password temporary file."
INIT_OUT="$(mktemp /tmp/ghes-init.XXXXXX.out)" || die "could not create initialization-response temporary file."
SETTINGS_OUT="$(mktemp /tmp/ghes-settings.XXXXXX.out)" || die "could not create settings-response temporary file."
SSH_OUT="$(mktemp /tmp/ghes-ssh.XXXXXX.out)" || die "could not create SSH-response temporary file."
CERT_FILE="$(mktemp /tmp/ghes-tls.XXXXXX.crt)" || die "could not create TLS-certificate temporary file."
KEY_FILE="$(mktemp /tmp/ghes-tls.XXXXXX.key)" || die "could not create TLS-key temporary file."
CA_FILE="$(mktemp /tmp/ghes-tls.XXXXXX.ca)" || die "could not create TLS-CA temporary file."
COMBINED_FILE="$(mktemp /tmp/ghes-tls.XXXXXX.pem)" || die "could not create combined-PEM temporary file."
HIMDS_HEADERS="$(mktemp /tmp/ghes-himds-headers.XXXXXX.out)" || die "could not create Arc HIMDS-header temporary file."
TOKEN_OUT="$(mktemp /tmp/ghes-token.XXXXXX.json)" || die "could not create Arc token-response temporary file."
SECRET_OUT="$(mktemp /tmp/ghes-secret.XXXXXX.json)" || die "could not create Key Vault-response temporary file."
HIMDS_ENDPOINT="http://127.0.0.1:40342/metadata/identity/oauth2/token"
KEYVAULT_RESOURCE="https://vault.azure.net"
HIMDS_API_VERSION="2020-06-01"
KEYVAULT_API_VERSION="7.4"
ACCESS_TOKEN=""; HIMDS_CHALLENGE=""

lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Existing builders add quotes; return only the escaped JSON string contents.
json_escape() { printf '%s' "$1" | jq -Rsr 'tojson | .[1:-1]' 2>/dev/null; }

# Build a JSON array of strings from a comma-separated list (trims spaces, skips empty items).
json_str_array() {
    local csv=$1 out='' first=1 item esc oldifs=$IFS
    IFS=','
    for item in $csv; do
        IFS=$oldifs
        item="${item#"${item%%[![:space:]]*}"}"; item="${item%"${item##*[![:space:]]}"}"
        if [[ -n "$item" ]]; then
            esc=$(json_escape "$item") || return 1
            if [[ $first -eq 1 ]]; then out="\"$esc\""; first=0; else out="$out,\"$esc\""; fi
        fi
        IFS=','
    done
    IFS=$oldifs
    printf '[%s]' "$out"
}

# Build the ldap settings object for the Manage API (mirrors the PowerShell ConvertTo-GhesLdapSettings shape).
# base is a single DN (which itself contains commas) -> wrap as a one-element array, not CSV-split.
build_ldap_json() {
    local host base uid bind_dn password method user_groups admin_group
    host=$(json_escape "$GHES_LDAP_HOST") || return 1
    base=$(json_escape "$GHES_LDAP_BASE") || return 1
    uid=$(json_escape "$GHES_LDAP_UID") || return 1
    bind_dn=$(json_escape "$GHES_LDAP_BIND_DN") || return 1
    password=$(json_escape "$GHES_LDAP_BIND_PASSWORD") || return 1
    method=$(json_escape "$LMETHOD") || return 1
    user_groups=$(json_str_array "$GHES_LDAP_USER_GROUPS") || return 1
    admin_group=$(json_escape "$GHES_LDAP_ADMIN_GROUP") || return 1
    printf '{"host":"%s","port":%s,"base":["%s"],"uid":"%s","bind_dn":"%s","password":"%s","method":"%s","user_groups":%s,"admin_group":"%s","sync_enabled":true}' \
        "$host" "$GHES_LDAP_PORT" "$base" "$uid" "$bind_dn" "$password" "$method" "$user_groups" "$admin_group"
}

# ---- Preconditions ----------------------------------------------------------
[[ "${EUID:-$(id -u)}" -eq 0 ]] || die "must run as root (Arc Linux Run Command runs as root by default)."
command -v ghe-config-apply >/dev/null 2>&1 || die "ghe-config-apply not found - this does not look like a GHES appliance."
[[ -n "$GHES_HOSTNAME" ]]      || die "GHES_HOSTNAME is required."

# ---- Key Vault input adapter ------------------------------------------------
for v in GHES_KEYVAULT_URI GHES_LICENSE_PART1_SECRET_NAME GHES_LICENSE_PART2_SECRET_NAME GHES_MGMT_PASSWORD_SECRET_NAME; do
    [[ -n "${!v}" ]] || die "$v is required."
done
for v in GHES_CONFIGURE_LDAP GHES_CONFIGURE_TLS GHES_INSTALL_TLS_CA; do
    printf -v "$v" '%s' "$(lc "${!v}")"
    [[ "${!v}" == "true" || "${!v}" == "false" ]] || die "$v must be true or false."
done
if [[ "$GHES_CONFIGURE_LDAP" == "true" ]]; then
    for v in GHES_LDAP_HOST GHES_LDAP_BASE GHES_LDAP_BIND_DN GHES_LDAP_USER_GROUPS GHES_LDAP_BIND_PASSWORD_SECRET_NAME; do
        [[ -n "${!v}" ]] || die "$v is required when LDAP is requested."
    done
fi
if [[ "$GHES_CONFIGURE_TLS" == "true" ]]; then
    [[ -n "$GHES_TLS_CERT_SECRET_NAME" && -n "$GHES_TLS_KEY_SECRET_NAME" ]] \
        || die "TLS certificate and key secret names are both required."
fi
if [[ "$GHES_INSTALL_TLS_CA" == "true" ]]; then
    [[ "$GHES_CONFIGURE_TLS" == "true" && -n "$GHES_TLS_CA_SECRET_NAME" ]] \
        || die "CA installation requires TLS and a CA secret name."
fi
[[ "$(lc "$GHES_KEYVAULT_URI")" =~ ^https://[A-Za-z0-9-]+[.]vault[.]azure[.]net(:443)?/?$ ]] \
    || die "Invalid Key Vault URI."

get_json_string() {
    jq -esjr --arg field "$2" \
        'select(length == 1) | .[0][$field] | select(type == "string" and length > 0)' \
        "$1" 2>/dev/null
}

himds_status=$(curl -sS -D "$HIMDS_HEADERS" -o /dev/null -w '%{http_code}' \
    --connect-timeout 5 --max-time 15 -H 'Metadata: true' --get \
    --data-urlencode "api-version=${HIMDS_API_VERSION}" \
    --data-urlencode "resource=${KEYVAULT_RESOURCE}" "$HIMDS_ENDPOINT" 2>/dev/null || echo 000)
himds_status="${himds_status: -3}"
[[ "$himds_status" == "401" ]] || die "Arc HIMDS challenge request failed (HTTP ${himds_status})."
challenge_file=""
quoted_realm='^"([^"]+)"[[:space:]]*$'
plain_realm='^([^[:space:]]+)[[:space:]]*$'
while IFS= read -r header || [[ -n "$header" ]]; do
    header="${header%$'\r'}"
    [[ "$(lc "${header%%:*}")" == "www-authenticate" ]] || continue
    header_value="${header#*:}"
    [[ "$(lc "${header_value%%=*}")" =~ ^[[:space:]]*basic[[:space:]]+realm$ ]] || continue
    realm="${header_value#*=}"
    if [[ "$realm" =~ $quoted_realm || "$realm" =~ $plain_realm ]]; then
        challenge_file="${BASH_REMATCH[1]}"
        break
    fi
done < "$HIMDS_HEADERS"
[[ -n "$challenge_file" ]] || die "Arc HIMDS challenge response was missing the challenge-file path."
unset header header_value realm quoted_realm plain_realm
[[ "$challenge_file" == /* && -f "$challenge_file" && ! -L "$challenge_file" ]] \
    || die "Arc HIMDS returned an invalid challenge-file path."
challenge_owner=$(stat -c '%U' "$challenge_file" 2>/dev/null) || die "Could not inspect Arc HIMDS challenge owner."
challenge_group=$(stat -c '%G' "$challenge_file" 2>/dev/null) || die "Could not inspect Arc HIMDS challenge group."
challenge_mode=$(stat -c '%a' "$challenge_file" 2>/dev/null) || die "Could not inspect Arc HIMDS challenge permissions."
[[ "$challenge_mode" =~ ^[0-7]{3,4}$ ]] || die "Arc HIMDS challenge permissions are unsafe."
challenge_mode_value=$((8#$challenge_mode))
case "${challenge_owner}:${challenge_group}" in
    root:root|root:himds|himds:himds) ;;
    *) die "Arc HIMDS challenge ownership is unsafe." ;;
esac
[[ -r "$challenge_file" ]] || die "Arc HIMDS challenge file is not readable."
(( (challenge_mode_value & 0007) == 0 && (challenge_mode_value & 0030) == 0 )) \
    || die "Arc HIMDS challenge permissions are unsafe."
HIMDS_CHALLENGE=$(<"$challenge_file") || die "Could not read the Arc HIMDS challenge file."
[[ -n "$HIMDS_CHALLENGE" && "$HIMDS_CHALLENGE" =~ ^[A-Za-z0-9+/=_-]+$ ]] \
    || die "Arc HIMDS challenge file was empty or invalid."

himds_status=$(printf 'header = "Authorization: Basic %s"\n' "$HIMDS_CHALLENGE" |
    curl -sS -o "$TOKEN_OUT" -w '%{http_code}' --connect-timeout 5 --max-time 30 \
        -H 'Metadata: true' -K - --get --data-urlencode "api-version=${HIMDS_API_VERSION}" \
        --data-urlencode "resource=${KEYVAULT_RESOURCE}" "$HIMDS_ENDPOINT" 2>/dev/null || echo 000)
himds_status="${himds_status: -3}"
unset HIMDS_CHALLENGE challenge_file challenge_owner challenge_group challenge_mode challenge_mode_value
[[ "$himds_status" == "200" ]] || die "Arc HIMDS token request failed (HTTP ${himds_status})."
ACCESS_TOKEN=$(get_json_string "$TOKEN_OUT" access_token) || die "Arc HIMDS token response was invalid."
rm -f "$TOKEN_OUT" || die "Could not remove the Arc HIMDS token response."

fetch_keyvault_secret() {
    local secret_name="$1" status attempt delay=5 max_attempts=6
    [[ "$secret_name" =~ ^[A-Za-z0-9-]+$ ]] || die "Invalid Key Vault secret name."
    for ((attempt = 1; attempt <= max_attempts; attempt++)); do
        : >"$SECRET_OUT" || die "Could not clear the Key Vault response file."
        status=$(printf 'header = "Authorization: Bearer %s"\n' "$ACCESS_TOKEN" |
            curl -sS -o "$SECRET_OUT" -w '%{http_code}' --connect-timeout 10 --max-time 60 \
                -K - --get --data-urlencode "api-version=${KEYVAULT_API_VERSION}" \
                "${GHES_KEYVAULT_URI%/}/secrets/${secret_name}" 2>/dev/null || echo 000)
        status="${status: -3}"
        [[ "$status" == "200" ]] && return 0
        if [[ "$status" =~ ^(401|403)$ && "$attempt" -lt "$max_attempts" ]]; then
            log "Key Vault authorization is not ready (HTTP ${status}); retrying in ${delay}s (${attempt}/${max_attempts})."
            sleep "$delay"
            delay=$((delay < 40 ? delay * 2 : 60))
            continue
        fi
        die "Key Vault secret retrieval failed (HTTP ${status}, attempt ${attempt}/${max_attempts}); response body suppressed."
    done
}

fetch_keyvault_secret "$GHES_LICENSE_PART1_SECRET_NAME"
LICENSE_PART1=$(get_json_string "$SECRET_OUT" value) || die "First license secret response invalid."
fetch_keyvault_secret "$GHES_LICENSE_PART2_SECRET_NAME"
LICENSE_PART2=$(get_json_string "$SECRET_OUT" value) || die "Second license secret response invalid."
GHES_LICENSE_B64="${LICENSE_PART1}${LICENSE_PART2}"
unset LICENSE_PART1 LICENSE_PART2
fetch_keyvault_secret "$GHES_MGMT_PASSWORD_SECRET_NAME"
GHES_MGMT_PASSWORD=$(get_json_string "$SECRET_OUT" value) || die "Management password secret response invalid."
if [[ "$GHES_CONFIGURE_LDAP" == "true" ]]; then
    fetch_keyvault_secret "$GHES_LDAP_BIND_PASSWORD_SECRET_NAME"
    jq -es 'select(length == 1) | .[0].value |
        select(type == "string" and length > 0) | test("[\r\n]") | not' \
        "$SECRET_OUT" >/dev/null 2>&1 \
        || die "LDAP bind password secret must be a single nonempty string without CR/LF characters."
    GHES_LDAP_BIND_PASSWORD=$(get_json_string "$SECRET_OUT" value) || die "LDAP password secret response invalid."
fi
if [[ "$GHES_CONFIGURE_TLS" == "true" ]]; then
    fetch_keyvault_secret "$GHES_TLS_CERT_SECRET_NAME"
    GHES_TLS_CERT_B64=$(get_json_string "$SECRET_OUT" value) || die "TLS certificate secret response invalid."
    fetch_keyvault_secret "$GHES_TLS_KEY_SECRET_NAME"
    GHES_TLS_KEY_B64=$(get_json_string "$SECRET_OUT" value) || die "TLS key secret response invalid."
    if [[ "$GHES_INSTALL_TLS_CA" == "true" ]]; then
        fetch_keyvault_secret "$GHES_TLS_CA_SECRET_NAME"
        GHES_TLS_CA_B64=$(get_json_string "$SECRET_OUT" value) || die "TLS CA secret response invalid."
    fi
fi
rm -f "$SECRET_OUT" "$HIMDS_HEADERS" || die "Could not remove Key Vault authentication/secret response files."
unset ACCESS_TOKEN
# ---- End Key Vault input adapter --------------------------------------------

[[ -n "$GHES_MGMT_PASSWORD" ]] || die "GHES_MGMT_PASSWORD is required (Key Vault secret)."
[[ -n "$GHES_LICENSE_B64" ]]   || die "GHES_LICENSE_B64 is required (Key Vault secrets)."

SUBDOM="$(lc "$GHES_SUBDOMAIN_ISOLATION")"; [[ "$SUBDOM" == "true"   || "$SUBDOM" == "false" ]]   || SUBDOM="false"
SIGNUP="$(lc "$GHES_SIGNUP_ENABLED")";      [[ "$SIGNUP" == "true"   || "$SIGNUP" == "false" ]]   || SIGNUP="false"
PUBPAGES="$(lc "$GHES_PUBLIC_PAGES")";      [[ "$PUBPAGES" == "true" || "$PUBPAGES" == "false" ]] || PUBPAGES="false"
PORT="$GHES_MANAGE_PORT"
BASE="https://127.0.0.1:${PORT}"

# LDAP is enabled when the host/base/bind are supplied. Validate the full set together so a partial
# configuration fails fast instead of half-applying auth settings.
LDAP_ENABLED=false
LMETHOD="SSL"
if [[ -n "$GHES_LDAP_HOST" || -n "$GHES_LDAP_BASE" || -n "$GHES_LDAP_BIND_DN" || -n "$GHES_LDAP_USER_GROUPS" ]]; then
    [[ -n "$GHES_LDAP_HOST" ]]          || die "GHES_LDAP_HOST is required to configure LDAP."
    [[ -n "$GHES_LDAP_BASE" ]]          || die "GHES_LDAP_BASE (base DN) is required to configure LDAP."
    [[ -n "$GHES_LDAP_BIND_DN" ]]       || die "GHES_LDAP_BIND_DN is required to configure LDAP."
    [[ -n "$GHES_LDAP_BIND_PASSWORD" ]] || die "GHES_LDAP_BIND_PASSWORD is required to configure LDAP (Key Vault secret)."
    [[ -n "$GHES_LDAP_USER_GROUPS" ]]   || die "GHES_LDAP_USER_GROUPS is required to configure LDAP."
    LMETHOD="$GHES_LDAP_METHOD"; [[ "$LMETHOD" == "Plain" || "$LMETHOD" == "SSL" ]] || LMETHOD="SSL"
    if [[ "$GHES_LDAP_PORT" =~ ^[0-9]+$ ]]; then
        GHES_LDAP_PORT="$GHES_LDAP_PORT"
    elif [[ "$LMETHOD" == "SSL" ]]; then
        GHES_LDAP_PORT=636
    else
        GHES_LDAP_PORT=389
    fi
    LDAP_ENABLED=true
fi

# TLS is enabled when both the cert and key are supplied. Validate together so a partial config fails
# fast instead of installing half a cert. The CA is independently optional.
TLS_ENABLED=false
if [[ -n "$GHES_TLS_CERT_B64" || -n "$GHES_TLS_KEY_B64" ]]; then
    [[ -n "$GHES_TLS_CERT_B64" ]] || die "GHES_TLS_KEY_B64 was supplied without GHES_TLS_CERT_B64 (both are required to install a TLS cert)."
    [[ -n "$GHES_TLS_KEY_B64" ]]  || die "GHES_TLS_CERT_B64 was supplied without GHES_TLS_KEY_B64 (both are required; the key is a Key Vault secret)."
    TLS_ENABLED=true
fi

if [[ -n "$GHES_SSH_PUBLIC_KEY" && -n "$GHES_SSH_PUBLIC_KEY_B64" ]]; then
    die "Specify only one of GHES_SSH_PUBLIC_KEY or GHES_SSH_PUBLIC_KEY_B64."
fi

if [[ -n "$GHES_SSH_PUBLIC_KEY_B64" ]]; then
    GHES_SSH_PUBLIC_KEY="$(printf '%s' "$GHES_SSH_PUBLIC_KEY_B64" | tr -d '[:space:]' | base64 -d 2>/dev/null)" \
        || die "failed to base64-decode GHES_SSH_PUBLIC_KEY_B64."
fi

GHES_SSH_PUBLIC_KEY="${GHES_SSH_PUBLIC_KEY//$'\r'/}"
GHES_SSH_PUBLIC_KEY="${GHES_SSH_PUBLIC_KEY//$'\n'/}"

log "hostname=${GHES_HOSTNAME} port=${PORT} subdomain_isolation=${SUBDOM} signup_enabled=${SIGNUP} public_pages=${PUBPAGES} ldap=${LDAP_ENABLED} tls=${TLS_ENABLED}"

# Decode the license (strip any whitespace/newlines first), lock it down.
printf '%s' "$GHES_LICENSE_B64" | tr -d '[:space:]' | base64 -d > "$LIC_FILE" 2>/dev/null \
    || die "failed to base64-decode GHES_LICENSE_B64."
[[ -s "$LIC_FILE" ]] || die "decoded license file is empty."
chmod 600 "$LIC_FILE" || die "could not protect license file."

# Stage the management-console password in a 0600 temp file so it never appears on any process
# command line (/proc/<pid>/cmdline is world-readable); curl reads it from the file / a stdin config.
printf '%s' "$GHES_MGMT_PASSWORD" > "$PW_FILE" || die "could not write management-console password file."
chmod 600 "$PW_FILE" || die "could not protect management-console password file."

# Emit a curl config (on stdin, via `curl -K -`) carrying the Basic-auth credential, so it stays
# off argv. Backslash/quote are escaped for curl's quoted-value syntax.
auth_config() {
    local esc=${GHES_MGMT_PASSWORD//\\/\\\\}
    esc=${esc//\"/\\\"}
    printf 'user = "api_key:%s"\n' "$esc"
}

# ---- Helpers ----------------------------------------------------------------
# GET the settings endpoint; prints the HTTP code. 200 => Manage API is answering.
manage_api_code() {
    auth_config | curl -K - -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 --max-time 30 \
        "${BASE}/manage/v1/config/settings" 2>/dev/null || echo 000
}

apply_in_progress() { pgrep -f 'ghe-config-apply' >/dev/null 2>&1; }

settings_json_compact() {
    jq -ecs 'select(length == 1) | .[0] | select(type == "object")' "$SETTINGS_OUT" 2>/dev/null
}

wait_apply_idle() {
    local deadline
    deadline=$(( $(date +%s) + GHES_APPLY_IDLE_TIMEOUT_SEC ))
    while (( $(date +%s) < deadline )); do
        if ! apply_in_progress; then
            return 0
        fi
        sleep 5
    done
    return 1
}

# ---- 1) First-boot init: upload license + set management-console password ----
init_ghes() {
    local code
    log "initializing via ${BASE}/manage/v1/config/init"
    code=$(curl -k -sS -o "$INIT_OUT" -w '%{http_code}' --connect-timeout 15 --max-time 120 \
        -X POST -F "license=@${LIC_FILE}" -F "password=<${PW_FILE}" \
        "${BASE}/manage/v1/config/init" 2>/dev/null || echo 000)
    case "$code" in
        202) log "init accepted (HTTP 202)."; return 0 ;;
        400) if grep -qiE 'password[[:space:]]+already[[:space:]]+set' "$INIT_OUT" 2>/dev/null; then
                 log "instance already initialized (password already set) - continuing."; return 0
             fi ;;
    esac
    log "manage init returned HTTP ${code}; trying legacy /setup/api/start."
    code=$(curl -k -sS -o "$INIT_OUT" -w '%{http_code}' --connect-timeout 15 --max-time 120 \
        -X POST -F "license=@${LIC_FILE}" -F "password=<${PW_FILE}" \
        "${BASE}/setup/api/start" 2>/dev/null || echo 000)
    case "$code" in
        200|201|202) log "legacy init accepted (HTTP ${code})."; return 0 ;;
        400) if grep -qiE 'password[[:space:]]+already[[:space:]]+set' "$INIT_OUT" 2>/dev/null; then
                 log "instance already initialized - continuing."; return 0
             fi ;;
    esac
    log "init failed (HTTP ${code}); response body suppressed."
    return 1
}

# ---- 2) Wait for the initial (init-triggered) apply to settle ---------------
wait_ready() {
    local deadline code
    deadline=$(( $(date +%s) + GHES_READY_TIMEOUT_MIN * 60 ))
    log "waiting up to ${GHES_READY_TIMEOUT_MIN}m for Manage API + initial apply to settle."
    while (( $(date +%s) < deadline )); do
        code=$(manage_api_code)
        if [[ "$code" == "200" ]] && ! apply_in_progress; then
            log "Manage API ready (HTTP 200) and no apply in progress."
            return 0
        fi
        log "not ready yet (manage_api=${code}, apply_running=$(apply_in_progress && echo yes || echo no)); retrying in 30s."
        sleep 30
    done
    return 1
}

# ---- 3) Stage core settings via the Manage API ------------------------------
stage_settings() {
    local body code ldap_json
    if [[ "$LDAP_ENABLED" == "true" ]]; then
        ldap_json=$(build_ldap_json) || die "could not serialize LDAP settings."
        body=$(printf '{"github_hostname":"%s","subdomain_isolation":%s,"signup_enabled":%s,"public_pages":%s,"auth_mode":"ldap","ldap":%s}' \
            "$GHES_HOSTNAME" "$SUBDOM" "$SIGNUP" "$PUBPAGES" "$ldap_json") \
            || die "could not build settings request."
    else
        body=$(printf '{"github_hostname":"%s","subdomain_isolation":%s,"signup_enabled":%s,"public_pages":%s}' \
            "$GHES_HOSTNAME" "$SUBDOM" "$SIGNUP" "$PUBPAGES") \
            || die "could not build settings request."
    fi
    log "staging settings via PUT ${BASE}/manage/v1/config/settings$([[ "$LDAP_ENABLED" == "true" ]] && printf ' (auth_mode=ldap, host=%s:%s)' "$GHES_LDAP_HOST" "$GHES_LDAP_PORT")"
    if ! code=$(auth_config | curl -K - -k -sS -o "$SETTINGS_OUT" -w '%{http_code}' --connect-timeout 15 --max-time 120 \
        -H 'Content-Type: application/json' \
        -X PUT --data-binary @<(printf '%s' "$body") "${BASE}/manage/v1/config/settings" 2>/dev/null); then
        die "settings PUT failed: transport or local I/O error."
    fi
    if [[ "$code" =~ ^2[0-9]{2}$ ]]; then
        log "settings staged (HTTP ${code})."
        return 0
    fi
    log "settings response body suppressed."
    die "settings PUT failed (HTTP ${code})."
}

# ---- 4) Apply configuration on-box (canonical, runs as root) ----------------
apply_config() {
    local phase logf rc pid last_line total_lines
    phase="${1:-apply}"
    logf="/data/user/common/ghe-config-apply.$(date -u +%Y%m%d%H%M%S).log"
    last_line=0
    log "running ghe-config-apply for '${phase}' (timeout ${GHES_APPLY_TIMEOUT_MIN}m); log: ${logf}"
    timeout "${GHES_APPLY_TIMEOUT_MIN}m" ghe-config-apply >"$logf" 2>&1 &
    pid=$!

    while kill -0 "$pid" 2>/dev/null; do
        if [[ -f "$logf" ]]; then
            total_lines=$(wc -l < "$logf" 2>/dev/null || echo 0)
            if (( total_lines > last_line )); then
                log "${phase}: apply progress available in protected on-box log."
                last_line=$total_lines
            fi
        fi
        sleep "$GHES_APPLY_POLL_SEC"
    done

    wait "$pid"; rc=$?

    if [[ -f "$logf" ]]; then
        total_lines=$(wc -l < "$logf" 2>/dev/null || echo 0)
        if (( total_lines > last_line )); then
            log "${phase}: apply progress available in protected on-box log."
        fi
    fi

    if ! wait_apply_idle; then
        die "ghe-config-apply for '${phase}' exited, but appliance still reports a running apply process after ${GHES_APPLY_IDLE_TIMEOUT_SEC}s."
    fi

    log "ghe-config-apply exit code: ${rc}"
    log "Apply log retained on-box (${phase}): ${logf}; contents suppressed."
    if [[ "$rc" == "124" ]]; then
        die "ghe-config-apply for '${phase}' timed out after ${GHES_APPLY_TIMEOUT_MIN} minutes."
    fi
    return "$rc"
}

confirm_settings() {
    local context code compact
    context="${1:-current state}"

    if ! code=$(auth_config | curl -K - -k -sS -o "$SETTINGS_OUT" -w '%{http_code}' --connect-timeout 15 --max-time 60 \
        "${BASE}/manage/v1/config/settings" 2>/dev/null); then
        die "failed to fetch settings during '${context}': transport or local I/O error."
    fi
    [[ "$code" =~ ^2[0-9]{2}$ ]] || die "failed to fetch settings during '${context}' (HTTP ${code})."

    compact="$(settings_json_compact)" \
        || die "settings verification failed (${context}): expected one valid JSON object."

    printf '%s' "$compact" | jq -e --arg expected "$GHES_HOSTNAME" \
        '.github_hostname == $expected' >/dev/null 2>&1 \
        || die "settings verification failed (${context}): github_hostname is not '${GHES_HOSTNAME}'."
    printf '%s' "$compact" | jq -e --argjson expected "$SUBDOM" \
        '.subdomain_isolation == $expected' >/dev/null 2>&1 \
        || die "settings verification failed (${context}): subdomain_isolation is not '${SUBDOM}'."
    printf '%s' "$compact" | jq -e --argjson expected "$SIGNUP" \
        '.signup_enabled == $expected' >/dev/null 2>&1 \
        || die "settings verification failed (${context}): signup_enabled is not '${SIGNUP}'."
    printf '%s' "$compact" | jq -e --argjson expected "$PUBPAGES" \
        '.public_pages == $expected' >/dev/null 2>&1 \
        || die "settings verification failed (${context}): public_pages is not '${PUBPAGES}'."

    if [[ "$LDAP_ENABLED" == "true" ]]; then
        printf '%s' "$compact" | jq -e '.auth_mode == "ldap"' >/dev/null 2>&1 \
            || die "settings verification failed (${context}): auth_mode is not ldap."
        printf '%s' "$compact" | jq -e --arg expected "$GHES_LDAP_HOST" \
            '.ldap.host == $expected' >/dev/null 2>&1 \
            || die "settings verification failed (${context}): LDAP host not persisted."
        printf '%s' "$compact" | jq -e --argjson expected "$GHES_LDAP_PORT" \
            '.ldap.port == $expected' >/dev/null 2>&1 \
            || die "settings verification failed (${context}): LDAP port not persisted."
        printf '%s' "$compact" | jq -e --arg expected "$LMETHOD" \
            '.ldap.method == $expected' >/dev/null 2>&1 \
            || die "settings verification failed (${context}): LDAP method not persisted."
    fi

    log "settings verification passed (${context})."
}

configure_ssh() {
    local body code key_core escaped_key
    [[ -n "$GHES_SSH_PUBLIC_KEY" ]] || { log "SSH: GHES_SSH_PUBLIC_KEY[_B64] not supplied - skipping SSH key upload."; return 0; }

    key_core="$(printf '%s' "$GHES_SSH_PUBLIC_KEY" | awk '{print $1" "$2}')"
    [[ "$key_core" =~ ^[^[:space:]]+[[:space:]][A-Za-z0-9+/=]+$ ]] || die "SSH: GHES_SSH_PUBLIC_KEY must be OpenSSH format '<type> <base64> [comment]'."

    escaped_key=$(json_escape "$GHES_SSH_PUBLIC_KEY") || die "SSH: could not serialize public key."
    body=$(printf '{"key":"%s"}' "$escaped_key") || die "SSH: could not build key-upload request."
    log "SSH: uploading supplied public key via POST ${BASE}/manage/v1/access/ssh."
    if ! code=$(auth_config | curl -K - -k -sS -o "$SSH_OUT" -w '%{http_code}' --connect-timeout 15 --max-time 120 \
        -H 'Content-Type: application/json' \
        -X POST --data "$body" "${BASE}/manage/v1/access/ssh" 2>/dev/null); then
        die "SSH key upload failed: transport or local I/O error."
    fi
    [[ "$code" =~ ^2[0-9]{2}$ ]] || die "SSH key upload failed (HTTP ${code})."

    if ! code=$(auth_config | curl -K - -k -sS -o "$SSH_OUT" -w '%{http_code}' --connect-timeout 15 --max-time 60 \
        "${BASE}/manage/v1/access/ssh" 2>/dev/null); then
        die "SSH key verification GET failed: transport or local I/O error."
    fi
    [[ "$code" =~ ^2[0-9]{2}$ ]] || die "SSH key verification GET failed (HTTP ${code})."
    grep -Fq "$key_core" "$SSH_OUT" || die "SSH key upload verification failed: key not present in GHES authorized key list."
    log "SSH: public key is present in GHES authorized SSH keys."
}

disable_cloud_init() {
    log "cloud-init: creating /etc/cloud/cloud-init.disabled."
    touch /etc/cloud/cloud-init.disabled || die "cloud-init: failed to create /etc/cloud/cloud-init.disabled."
    [[ -f /etc/cloud/cloud-init.disabled ]] || die "cloud-init: disable marker file was not created."
    log "cloud-init: disable marker file present."
}

verify_tls_certificate() {
    [[ "$TLS_ENABLED" == "true" ]] || return 0
    local expected served deadline remaining attempt_timeout delay last_error
    expected=$(openssl x509 -in "$CERT_FILE" -noout -fingerprint -sha256 2>/dev/null) \
        || die "TLS verification failed: could not read or parse the supplied leaf certificate."
    [[ -n "$expected" ]] || die "TLS verification failed: supplied leaf fingerprint is empty."
    log "TLS: verifying supplied leaf certificate against local HTTPS (up to 300s)."
    deadline=$((SECONDS + 300))
    last_error="HTTPS was not available."
    while (( SECONDS < deadline )); do
        remaining=$((deadline - SECONDS))
        (( remaining > 0 )) || break
        attempt_timeout=$((remaining < 10 ? remaining : 10))
        # Reuse the protected response file; do not expose handshake/certificate output.
        if timeout --signal=KILL "${attempt_timeout}s" openssl s_client \
            -connect 127.0.0.1:443 -servername "$GHES_HOSTNAME" -showcerts \
            </dev/null >"$SETTINGS_OUT" 2>/dev/null \
            && served=$(openssl x509 -in "$SETTINGS_OUT" -noout -fingerprint -sha256 2>/dev/null); then
            if [[ "$served" == "$expected" ]] && (( SECONDS <= deadline )); then
                log "TLS: HTTPS serves the supplied leaf certificate."
                return 0
            fi
            last_error="HTTPS served a different leaf certificate."
        else
            last_error="HTTPS connection, handshake, or served-certificate read failed."
        fi
        remaining=$((deadline - SECONDS))
        if (( remaining > 0 )); then
            delay=$((remaining < 5 ? remaining : 5))
            sleep "$delay"
        fi
    done
    die "TLS verification failed after 300s: ${last_error}"
}

run_config_checks() {
    if command -v ghe-config-check >/dev/null 2>&1; then
        log "running ghe-config-check --error-checks-only."
        ghe-config-check --error-checks-only || die "ghe-config-check reported blocking errors."
    else
        log "ghe-config-check not found; skipping config-check validation."
    fi
}

# ---- 5) On-box endpoint self-verify (post-apply health) ---------------------
# Confirms the appliance is serving, from the box itself, using curl against localhost with the
# real vhost Host header. Non-fatal by default (apply already succeeded); set GHES_VERIFY_STRICT
# to fail the Run Command on a bad result.
verify_endpoints() {
    [[ "$(lc "$GHES_VERIFY")" == "true" ]] || { log "endpoint self-verify skipped (GHES_VERIFY=false)."; return 0; }

    local failures=0
    check_code() {  # $1=desc  $2=url  $3=expected-regex  [extra curl args...]
        local desc="$1" url="$2" expected="$3"; shift 3
        local code
        code=$(curl -k -sS -o /dev/null -w '%{http_code}' --connect-timeout 10 --max-time 30 "$@" "$url" 2>/dev/null || echo 000)
        if [[ "$code" =~ ^($expected)$ ]]; then
            log "verify PASS: ${desc} (HTTP ${code})"
        else
            log "verify FAIL: ${desc} (expected ${expected}, got ${code})"
            failures=$((failures + 1))
        fi
    }

    log "verifying appliance endpoints (Host: ${GHES_HOSTNAME})."
    check_code "web root serves a redirect"     "https://127.0.0.1/"             '301|302' -H "Host: ${GHES_HOSTNAME}"
    # /login is 200 (sign-in form) on a configured instance, or 302 when a fresh instance redirects
    # to /join (first-admin) or an SSO instance redirects to its IdP - all healthy/serving.
    check_code "login page reachable"           "https://127.0.0.1/login"        '200|301|302' -H "Host: ${GHES_HOSTNAME}"
    check_code "manage API requires auth"       "${BASE}/manage/v1/config/apply" '401'

    if (( failures > 0 )); then
        if [[ "$(lc "$GHES_VERIFY_STRICT")" == "true" ]]; then
            die "endpoint self-verify failed (${failures} check(s)) and GHES_VERIFY_STRICT=true."
        fi
        log "WARNING: endpoint self-verify reported ${failures} failure(s) (non-fatal; set GHES_VERIFY_STRICT=true to fail)."
    else
        log "endpoint self-verify: all checks passed."
    fi
    return 0
}

# ---- 3b) Optional: install a BYO TLS certificate -----------------------------------------------
# Decodes the supplied cert/key (and optional CA), validates PEM markers, and stages them with the
# appliance's native ghe-ssl-certificate-setup (falls back to writing the configured cert/key paths
# directly). The orchestrator runs this before the final apply so those changes are activated there.
configure_tls() {
    [[ "$TLS_ENABLED" == "true" ]] || { log "TLS: no cert supplied (GHES_TLS_CERT_B64 empty) - keeping the appliance self-signed cert."; return 0; }

    printf '%s' "$GHES_TLS_CERT_B64" | tr -d '[:space:]' | base64 -d > "$CERT_FILE" 2>/dev/null \
        || die "failed to base64-decode GHES_TLS_CERT_B64."
    printf '%s' "$GHES_TLS_KEY_B64"  | tr -d '[:space:]' | base64 -d > "$KEY_FILE"  2>/dev/null \
        || die "failed to base64-decode GHES_TLS_KEY_B64."
    chmod 600 "$CERT_FILE" "$KEY_FILE" || die "TLS: failed to protect decoded certificate/key files."
    [[ -s "$CERT_FILE" ]] || die "decoded TLS cert is empty."
    [[ -s "$KEY_FILE" ]]  || die "decoded TLS key is empty."
    grep -q 'BEGIN CERTIFICATE' "$CERT_FILE"      || die "GHES_TLS_CERT_B64 is not a PEM certificate (no 'BEGIN CERTIFICATE')."
    grep -qE 'BEGIN (RSA |EC )?PRIVATE KEY' "$KEY_FILE" || die "GHES_TLS_KEY_B64 is not a PEM private key."

    # ghe-ssl-certificate-setup reads a combined cert+key on stdin.
    cat "$CERT_FILE" "$KEY_FILE" > "$COMBINED_FILE" || die "TLS: failed to create combined certificate/key PEM."
    chmod 600 "$COMBINED_FILE" || die "TLS: failed to protect combined certificate/key PEM."

    log "TLS: installing supplied certificate (subdomain isolation needs a *.<host> wildcard SAN)."
    if command -v ghe-ssl-certificate-setup >/dev/null 2>&1; then
        ghe-ssl-certificate-setup -v < "$COMBINED_FILE" >"$SETTINGS_OUT" 2>&1 || die "ghe-ssl-certificate-setup failed; output suppressed."
    elif [[ -x /usr/local/share/enterprise/ghe-ssl-certificate-setup ]]; then
        /usr/local/share/enterprise/ghe-ssl-certificate-setup -v < "$COMBINED_FILE" >"$SETTINGS_OUT" 2>&1 || die "ghe-ssl-certificate-setup failed; output suppressed."
    else
        log "TLS: ghe-ssl-certificate-setup not found; writing ${GHES_TLS_CERT_PATH} + ${GHES_TLS_KEY_PATH} directly."
        mkdir -p "$(dirname "$GHES_TLS_CERT_PATH")" "$(dirname "$GHES_TLS_KEY_PATH")" \
            || die "TLS: failed to create certificate/key directories."
        if [[ -f "$GHES_TLS_CERT_PATH" ]]; then
            cp -f "$GHES_TLS_CERT_PATH" "${GHES_TLS_CERT_PATH}.$(date -u +%Y%m%d%H%M%S).bak" \
                || die "TLS: failed to back up existing certificate."
        fi
        if [[ -f "$GHES_TLS_KEY_PATH" ]]; then
            cp -f "$GHES_TLS_KEY_PATH" "${GHES_TLS_KEY_PATH}.$(date -u +%Y%m%d%H%M%S).bak" \
                || die "TLS: failed to back up existing private key."
        fi
        cp -f "$CERT_FILE" "$GHES_TLS_CERT_PATH" || die "TLS: failed to copy certificate."
        chown root:root "$GHES_TLS_CERT_PATH" || die "TLS: failed to set certificate ownership."
        chmod 0644 "$GHES_TLS_CERT_PATH" || die "TLS: failed to set certificate permissions."
        cp -f "$KEY_FILE" "$GHES_TLS_KEY_PATH" || die "TLS: failed to copy private key."
        chown root:root "$GHES_TLS_KEY_PATH" || die "TLS: failed to set private-key ownership."
        chmod 0600 "$GHES_TLS_KEY_PATH" || die "TLS: failed to set private-key permissions."
    fi

    if [[ -n "$GHES_TLS_CA_B64" ]]; then
        printf '%s' "$GHES_TLS_CA_B64" | tr -d '[:space:]' | base64 -d > "$CA_FILE" 2>/dev/null || die "failed to base64-decode GHES_TLS_CA_B64."
        if [[ -s "$CA_FILE" ]] && grep -q 'BEGIN CERTIFICATE' "$CA_FILE"; then
            if command -v ghe-ssl-ca-certificate-install >/dev/null 2>&1; then
                log "TLS: installing supplied CA/chain via ghe-ssl-ca-certificate-install."
                ghe-ssl-ca-certificate-install -c "$CA_FILE" >"$SETTINGS_OUT" 2>&1 || die "TLS: CA installation failed; output suppressed."
            elif [[ -x /usr/local/share/enterprise/ghe-ssl-ca-certificate-install ]]; then
                /usr/local/share/enterprise/ghe-ssl-ca-certificate-install -c "$CA_FILE" >"$SETTINGS_OUT" 2>&1 || die "TLS: CA installation failed; output suppressed."
            else
                die "TLS: CA installer unavailable for the supplied CA."
            fi
        else
            die "TLS: supplied CA did not decode to a nonempty PEM certificate."
        fi
    fi
    log "TLS: certificate staged."
    return 0
}

# ---- Orchestration ----------------------------------------------------------
init_ghes    || die "GHES first-boot initialization failed."
wait_ready   || die "GHES Manage API did not become ready within ${GHES_READY_TIMEOUT_MIN}m."
stage_settings
confirm_settings "after stage_settings"
configure_ssh

if [[ "$(lc "$GHES_SKIP_APPLY")" == "true" ]]; then
    log "GHES_SKIP_APPLY=true - settings staged (and SSH key uploaded if provided) but skipping ghe-config-apply."
    log "post-config completed (staged only)."
    exit 0
fi

if apply_config "first apply (settings/ldap/ssh)"; then
    confirm_settings "after first apply"
    configure_tls
    disable_cloud_init
    if ! apply_config "final apply (tls/cloud-init)"; then
        die "final ghe-config-apply reported a non-zero exit; see the apply log above."
    fi
    confirm_settings "after final apply"
    verify_tls_certificate
    run_config_checks
    verify_endpoints
    log "post-config completed successfully."
    if [[ "$TLS_ENABLED" == "true" ]]; then
        log "TLS: supplied certificate installed and activated by config-apply."
    else
        log "TLS: appliance self-signed certificate in use (no cert supplied). Run Enable-TLS or pass GHES_TLS_CERT_B64/KEY_B64 to replace it."
    fi
    if [[ "$LDAP_ENABLED" == "true" ]]; then
        log "LDAP auth-mode configured (auth_mode=ldap). REMINDER: Active Directory objects and DNS records remain MANUAL."
    else
        log "REMINDER: Active Directory objects, DNS records, and LDAP auth-mode remain MANUAL."
    fi
    exit 0
else
    die "first ghe-config-apply reported a non-zero exit; see the apply log above."
fi

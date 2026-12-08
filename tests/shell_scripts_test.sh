#!/usr/bin/env bash

# VERSION=2026.12.8.2

set -u

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export RF_DEPLOY_CHECK_ATTEMPTS=1
export RF_DEPLOY_CHECK_DELAY=0
export HEALTH_MAX_RETRIES=3
export HEALTH_RETRY_DELAY=0
TEST_TMP="${TMPDIR:-/tmp}/cloudflared-rf-tests.$$"
PASS_COUNT=0
FAIL_COUNT=0

cleanup() {
  rm -rf "$TEST_TMP"
}
trap cleanup EXIT

fail() {
  echo "not ok - $1"
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

pass() {
  echo "ok - $1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

assert_file_contains() {
  local file="$1"
  local pattern="$2"
  grep -Eq -- "$pattern" "$file" || {
    echo "Expected pattern '$pattern' in $file"
    return 1
  }
}

assert_file_not_contains() {
  local file="$1"
  local pattern="$2"
  ! grep -Eq -- "$pattern" "$file" || {
    echo "Unexpected pattern '$pattern' in $file"
    return 1
  }
}

run_test() {
  local name="$1"
  shift

  if [[ -n "${RF_TEST_FILTER:-}" && "$name" != *"$RF_TEST_FILTER"* ]]; then
    return 0
  fi

  mkdir -p "$TEST_TMP"
  local output
  local status
  output="$("$@" 2>&1)"
  status=$?
  if [[ $status -eq 0 ]]; then
    pass "$name"
  else
    [[ -n "$output" ]] && printf '%s\n' "$output"
    fail "$name"
  fi
}

make_workspace() {
  local ws
  ws="$(mktemp -d "$TEST_TMP/ws.XXXXXX")"
  mkdir -p "$ws/remotefalcon" "$ws/remotefalcon-backups" "$ws/.github/workflows" "$ws/image-builder/.github/workflows"

  cp "$ROOT_DIR/configure-rf.sh" "$ws/"
  cp "$ROOT_DIR/health_check.sh" "$ws/"
  cp "$ROOT_DIR/install.sh" "$ws/"
  cp "$ROOT_DIR/mongo_init.sh" "$ws/"
  cp "$ROOT_DIR/run_workflow.sh" "$ws/"
  cp "$ROOT_DIR/setup_cloudflare.sh" "$ws/"
  cp "$ROOT_DIR/shared_functions.sh" "$ws/"
  cp "$ROOT_DIR/sync_repo_secrets.sh" "$ws/"
  cp "$ROOT_DIR/update_containers.sh" "$ws/"
  cp "$ROOT_DIR/update_scripts.sh" "$ws/"
  cp "$ROOT_DIR/upgrade_installation.sh" "$ws/"
  cp "$ROOT_DIR/versitygw_init.sh" "$ws/"
  cp "$ROOT_DIR/remotefalcon/default.conf" "$ws/remotefalcon/"
  cp "$ROOT_DIR/remotefalcon/compose.yaml" "$ws/remotefalcon/"
  cp "$ROOT_DIR/image-builder/.github/workflows/build.yml" "$ws/image-builder/.github/workflows/"
  chmod +x "$ws"/*.sh

  cat > "$ws/remotefalcon/.env" <<'ENV'
DOMAIN=example.com
TUNNEL_TOKEN=old-token
REPO=username/repo
RF_BACKEND_IMAGE_REPO=ne0n09/cloudflared-remotefalcon
GITHUB_PAT=
HOST_ENV=production
DOCKERFILE=Dockerfile
VERSION=2025.1.1
CONTROL_PANEL_API=
VIEWER_API=
VIEWER_JWT_KEY=jwt-key
GOOGLE_MAPS_KEY=maps-key
PUBLIC_POSTHOG_KEY=posthog-key
POSTHOG_CLI_API_KEY=posthog-cli-key
PUBLIC_POSTHOG_HOST=https://us.i.posthog.com
GA_TRACKING_ID=GA-TEST
MIXPANEL_KEY=mixpanel
HOSTNAME_PARTS=2
SOCIAL_META=true
SWAP_CP=false
VIEWER_PAGE_SUBDOMAIN=viewer
OTEL_OPTS=
OTEL_URI=
MONGO_INITDB_ROOT_USERNAME=rfuser
MONGO_INITDB_ROOT_PASSWORD=rfpass
MONGO_APP_USERNAME=rfapp
MONGO_APP_PASSWORD=rfapppass
MONGO_URI=mongodb://${MONGO_APP_USERNAME}:${MONGO_APP_PASSWORD}@mongo:27017/remote-falcon?authSource=remote-falcon
IMAGES_S3_BUCKET=remote-falcon-images
IMAGES_CDN_ENDPOINT=https://images.example.com
S3_ENDPOINT=http://versitygw:7070
S3_ACCESS_KEY=123456
S3_SECRET_KEY=123456
VERSITYGW_PATH=/home/versitygw-volume
S3_ROOT_USER=12345678
S3_ROOT_PASSWORD=12345678
NGINX_CERT=example.com_origin_cert.pem
NGINX_KEY=example.com_origin_key.pem
CLIENT_HEADER=client-ip
ENV

  # Never let a host's real legacy MinIO path affect an isolated unit test.
  printf 'MINIO_PATH=%s\n' "$ws/legacy-minio-absent" >> "$ws/remotefalcon/.env"

  printf 'mock certificate\n' > "$ws/remotefalcon/example.com_origin_cert.pem"
  printf 'mock private key\n' > "$ws/remotefalcon/example.com_origin_key.pem"

  printf '%s\n' "$ws"
}

install_mocks() {
  local ws="$1"
  local bin="$ws/test-bin"
  mkdir -p "$bin"

  cat > "$bin/sudo" <<'MOCK'
#!/usr/bin/env bash
echo "sudo $*" >> "${MOCK_LOG_DIR}/commands.log"
exec "$@"
MOCK

  cat > "$bin/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

  cat > "$bin/tput" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

  cat > "$bin/df" <<'MOCK'
#!/usr/bin/env bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
if [[ "${MOCK_TMP_FULL:-false}" == "true" && "$*" == *"/tmp"* ]]; then
  printf 'tmpfs 2097152 2097152 0 100%% /tmp\n'
else
  printf 'tmpfs 2097152 4 2097148 1%% /tmp\n'
fi
MOCK

  cat > "$bin/envsubst" <<'MOCK'
#!/usr/bin/env bash
input="$(cat)"
eval "printf '%s' \"$input\""
MOCK

  cat > "$bin/openssl" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  rand)
    if [[ "$2" == "-hex" ]]; then
      printf '0123456789abcdef0123456789abcdef\n'
    else
      printf 'base64tunnelsecret\n'
    fi
    ;;
  genrsa)
    printf 'mock private key\n' > "$3"
    ;;
  req)
    out=""
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == "-out" ]]; then
        out="$2"
        shift 2
      else
        shift
      fi
    done
    printf 'mock csr\n' > "$out"
    ;;
  x509|rsa)
    printf 'mock public key\n'
    ;;
  *)
    exit 0
    ;;
esac
MOCK

  cat > "$bin/curl" <<'MOCK'
#!/usr/bin/env bash
echo "curl $*" >> "${MOCK_LOG_DIR}/commands.log"
args="$*"

if [[ "$args" == *"github.com/Remote-Falcon/remote-falcon-platform/archive/"*".tar.gz"* ]]; then
  out=""
  url=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-o" ]]; then
      out="$2"
      shift 2
    elif [[ "$1" == https://github.com/*/archive/*.tar.gz ]]; then
      url="$1"
      shift
    else
      shift
    fi
  done
  [[ -n "$out" && -n "$url" ]] || exit 1
  ref="${url##*/archive/}"
  ref="${ref%.tar.gz}"
  fixture=$(mktemp -d)
  mkdir -p "$fixture/remote-falcon-platform-$ref/apps/ui/src/utils/analytics"
  printf "export const options = { api_host: 'https://remotefalcon.com/rf-relay' };\n" > \
    "$fixture/remote-falcon-platform-$ref/apps/ui/src/utils/analytics/posthogOptions.js"
  tar -czf "$out" -C "$fixture" "remote-falcon-platform-$ref"
  rm -rf "$fixture"
elif [[ "$args" == *"-w %{http_code}"* ]]; then
  out=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-o" ]]; then
      out="$2"
      shift 2
    else
      shift
    fi
  done
  [[ -n "$out" ]] && printf '{"status":"UP"}\n' > "$out"
  printf '%s' "${MOCK_HTTP_CODE:-200}"
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits/6a96bdf"* ]]; then
  printf '{"sha":"6a96bdf111111111111111111111111111111111"}\n'
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits/f781ef4"* ]]; then
  printf '{"sha":"f781ef4222222222222222222222222222222222"}\n'
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits/1537f5e"* ]]; then
  printf '{"sha":"1537f5e333333333333333333333333333333333"}\n'
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits/40c5cdf"* ]]; then
  printf '{"sha":"40c5cdf444444444444444444444444444444444"}\n'
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits/d451653"* ]]; then
  printf '{"sha":"d451653555555555555555555555555555555555"}\n'
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits?sha=main&path=apps/external-api"* ]]; then
  printf '[{"sha":"deadbee1234567890abcdef1234567890abcdef1"}]\n'
elif [[ "$args" == *"/repos/Remote-Falcon/remote-falcon-platform/commits/"* ]]; then
  printf '{"sha":"abcdef1234567890abcdef1234567890abcdef12"}\n'
elif [[ "$args" == *"api.cloudflare.com/client/v4/accounts"* && "$args" != *"cfd_tunnel"* ]]; then
  printf '{"success":true,"result":[{"id":"acct-1","name":"Test Account"}]}\n'
elif [[ "$args" == *"/zones?name=example.com"* ]]; then
  printf '{"success":true,"result":[{"id":"zone-1","status":"active"}]}\n'
elif [[ "$args" == *"/dns_records"* && "$args" == *"-X GET"* ]]; then
  printf '{"success":true,"result":[]}\n'
elif [[ "$args" == *"/certificates"* ]]; then
  printf '{"success":true,"result":{"certificate":"mock certificate"}}\n'
elif [[ "$args" == *"/cfd_tunnel?name=rf-example.com"* ]]; then
  printf '{"success":true,"result":[]}\n'
elif [[ "$args" == *"/cfd_tunnel"* && "$args" == *"-X POST"* ]]; then
  printf '{"success":true,"result":{"id":"tunnel-1","token":"new-tunnel-token"}}\n'
elif [[ "$args" == *"external-api"* ]]; then
  printf 'mock release notes\n'
else
  printf '{"success":true,"result":[]}\n'
fi
MOCK

  cat > "$bin/jq" <<'MOCK'
#!/usr/bin/env bash
raw=false
exit_check=false
compact=false
filter=""
input_file=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -r)
      raw=true
      shift
      ;;
    -e)
      exit_check=true
      shift
      ;;
    -c)
      compact=true
      shift
      ;;
    --arg)
      shift 3
      ;;
    *)
      if [[ -n "$filter" && -f "$1" ]]; then
        input_file="$1"
      else
        filter="$1"
      fi
      shift
      ;;
  esac
done

if [[ -n "$input_file" ]]; then
  input="$(cat "$input_file")"
else
  input="$(cat)"
fi

case "$filter" in
  '.')
    printf '%s\n' "$input"
    ;;
  '.services.ui.image')
    printf '%s\n' "${MOCK_UI_IMAGE_REF:-ui:057e444}"
    ;;
  '.services | .ui.image, .nginx.image')
    printf '%s\n' "${MOCK_UI_IMAGE_REF:-ui:057e444}" "${MOCK_NGINX_IMAGE_REF:-nginx:1.31.10}"
    ;;
  '.sha // empty')
    echo "$input" | sed -n 's/.*"sha":"\([^"]*\)".*/\1/p'
    ;;
  '.[0].sha')
    echo "$input" | sed -n 's/.*"sha":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.token')
    echo "$input" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p'
    ;;
  '.name')
    echo "$input" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p'
    ;;
  '.status')
    echo "$input" | sed -n 's/.*"status":"\([^"]*\)".*/\1/p'
    ;;
  '.conclusion')
    echo "$input" | sed -n 's/.*"conclusion":"\([^"]*\)".*/\1/p'
    ;;
  '.status // "UNKNOWN"')
    echo "$input" | sed -n 's/.*"status":"\([^"]*\)".*/\1/p'
    ;;
  '.success'|'.success == true')
    [[ "$input" == *'"success":true'* ]]
    ;;
  '.result | length')
    if [[ "$input" == *'"result":[]'* ]]; then
      echo 0
    elif [[ "$input" == *'"result":['* ]]; then
      echo 1
    else
      echo 0
    fi
    ;;
  '.result[0].id')
    echo "$input" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.result[0].name')
    echo "$input" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.result[0].status')
    echo "$input" | sed -n 's/.*"status":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.result.id')
    echo "$input" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.result.token')
    echo "$input" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.result.certificate')
    echo "$input" | sed -n 's/.*"certificate":"\([^"]*\)".*/\1/p' | head -n 1
    ;;
  '.result.name_servers[]')
    ;;
  '[.result[] | select(.deleted_at == null)] | length // 0')
    echo 0
    ;;
  '[.result[] | select(.deleted_at == null)]')
    echo '[]'
    ;;
  'length // 0')
    if [[ "$input" == "[]" ]]; then echo 0; else echo 1; fi
    ;;
  '.errors[0].code // empty')
    ;;
  *)
    if $exit_check; then
      [[ "$input" == *'"success":true'* ]]
    else
      printf '%s\n' "$input"
    fi
    ;;
esac
MOCK

  cat > "$bin/gh" <<'MOCK'
#!/usr/bin/env bash
echo "gh $*" >> "${MOCK_LOG_DIR}/commands.log"

if [[ "$1 $2" == "auth status" ]]; then
  exit 0
elif [[ "$1 $2" == "api user" ]]; then
  printf 'testuser\n'
elif [[ "$1 $2" == "repo view" ]]; then
  exit 0
elif [[ "$1 $2 $3" == "secret set "* ]]; then
  value="$(cat)"
  echo "secret $3=$value repo=${6:-}" >> "${MOCK_LOG_DIR}/gh-secrets.log"
elif [[ "$1 $2" == "workflow run" ]]; then
  exit 0
elif [[ "$1 $2" == "run list" ]]; then
  printf '12345\n'
elif [[ "$1 $2" == "run view" ]]; then
  args="$*"
  if [[ "$args" == *'select(.status!="completed")'* ]]; then
    printf '0\n'
  elif [[ "$args" == *'select(.conclusion!="success")'* ]]; then
    printf '0\n'
  else
    printf '{"name":"build","status":"completed","conclusion":"success"}\n'
  fi
elif [[ "$1" == "api" ]]; then
  exit 0
fi
MOCK

  cat > "$bin/docker" <<'MOCK'
#!/usr/bin/env bash
echo "docker $*" >> "${MOCK_LOG_DIR}/commands.log"

if [[ "${MOCK_COMPOSE_CONFIG_FAIL:-}" == "true" && "$1" == "compose" && "$*" == *" config -q"* ]]; then
  exit 1
elif [[ "$1" == "compose" && "$*" == *" ps -q ui" && "${MOCK_UI_RUNNING:-}" == "true" ]]; then
  printf 'running-ui-id\n'
elif [[ "$1" == "compose" && "$*" == *" config --format json" && "${MOCK_UI_RUNNING:-}" == "true" ]]; then
  printf '%s\n' '{"services":{"ui":{"image":"ui:057e444"},"nginx":{"image":"nginx:1.31.10"}}}'
elif [[ "$1 $2" == "image inspect" && "${MOCK_UI_RUNNING:-}" == "true" && "${@: -1}" == "ui:057e444" ]]; then
  printf 'sha256:rebuilt-ui\n'
elif [[ "$1" == "inspect" && "${@: -1}" == "running-ui-id" ]]; then
  printf '%s\n' "${MOCK_RUNNING_UI_IMAGE:-sha256:old-ui}"
elif [[ "$1" == "compose" && "$*" == *" build ui" && "${MOCK_UI_BUILD_FAIL:-}" == "true" ]]; then
  exit 1
elif [[ "$1" == "compose" && "$*" == *" up -d "*" ui nginx" && "${MOCK_UI_RECREATE_FAIL:-}" == "true" ]]; then
  exit 1
elif [[ "${MOCK_LEGACY_MINIO_MISSING:-}" == "true" && "$1 $2" == "container inspect" ]]; then
  exit 1
elif [[ "${MOCK_MINIO_RUN_FAIL:-}" == "true" && "$1" == "run" && "$*" == *"coollabsio/minio:latest"* ]]; then
  exit 1
elif [[ "$1" == "run" && "$*" == *"--entrypoint /bin/mv"* ]]; then
  parent=""
  for ((i=1; i<=$#; i++)); do
    if [[ "${!i}" == "-v" ]]; then
      next=$((i + 1))
      mount_value="${!next}"
      parent="${mount_value%%:*}"
      break
    fi
  done
  source_path="${@: -2:1}"
  destination_path="${@: -1}"
  /bin/mv "$parent/${source_path##*/}" "$parent/${destination_path##*/}"
  exit 0
elif [[ "${MOCK_LEGACY_MINIO:-}" == "true" && "$1 $2" == "container inspect" ]]; then
  exit 0
elif [[ "${MOCK_LEGACY_MINIO:-}" == "true" && "$1" == "inspect" && "$*" == *".Config.Env"* ]]; then
  printf 'MINIO_ROOT_USER=legacy-user\nMINIO_ROOT_PASSWORD=legacy-password\n'
elif [[ "${MOCK_LEGACY_MINIO:-}" == "true" && "$1" == "inspect" && "$*" == *".State.Running"* ]]; then
  printf 'false\n'
elif [[ "${MOCK_LEGACY_MINIO:-}" == "true" && "$1" == "inspect" && "$*" == *".NetworkSettings.Networks"* && "$*" == *"versitygw"* ]]; then
  printf 'rf-network\n'
elif [[ "${MOCK_LEGACY_MINIO:-}" == "true" && "$1" == "inspect" && "$*" == *".NetworkSettings.Networks"* ]]; then
  printf 'legacy-network\n'
elif [[ "$1" == "compose" && "$*" == *"ps --services"* ]]; then
  if [[ -n "${MOCK_EXPECT_COMPOSE_ENV_FILE:-}" && "$*" != *" --env-file $MOCK_EXPECT_COMPOSE_ENV_FILE "* ]]; then
    echo 'WARN[0000] The "MONGO_APP_USERNAME" variable is not set. Defaulting to a blank string.' >&2
  fi
  printf '%s\n' ${MOCK_RUNNING_SERVICES:-}
elif [[ "$1" == "inspect" && "$*" == *"{{.Image}}"* ]]; then
  printf '%s\n' "${MOCK_OLD_IMAGE_ID:-}"
elif [[ "$1" == "inspect" && "$*" == *"{{.Config.Image}}"* ]]; then
  printf '%s\n' "${MOCK_OLD_IMAGE_REF:-}"
elif [[ "$1" == "ps" ]]; then
  printf 'ghcr.io/example/external-api:abc1234\n'
elif [[ "$1" == "logs" ]]; then
  container="${@: -1}"
  if [[ "$container" == "control-panel" && -n "${MOCK_CONTROL_PANEL_LOGS:-}" ]]; then
    printf '%s\n' "$MOCK_CONTROL_PANEL_LOGS"
  fi
  exit 0
elif [[ "$1" == "exec" && "$2" == "nginx" && "$*" == *"nginx -t"* ]]; then
  printf 'nginx: the configuration file /etc/nginx/nginx.conf syntax is ok\n'
  printf 'nginx: configuration file /etc/nginx/nginx.conf test is successful\n'
elif [[ "$1" == "exec" && "$*" == *"wget -qO- http://127.0.0.1:7070/health"* ]]; then
  printf 'OK\n'
elif [[ "$1" == "exec" && "$*" == *"list-users"* ]]; then
  printf 'ID AccessKey Role\n-- -------- ---\n'
elif [[ "$1" == "exec" && "$*" == *"list-buckets"* ]]; then
  if [[ -f "${MOCK_LOG_DIR}/bucket-owner" ]]; then
    printf 'Bucket Owner\n------ -----\nremote-falcon-images %s\n' "$(cat "${MOCK_LOG_DIR}/bucket-owner")"
  elif [[ "${MOCK_BUCKET_EXISTS:-}" == "true" ]]; then
    printf 'Bucket Owner\n------ -----\nremote-falcon-images 123456\n'
  else
    printf 'Bucket Owner\n------ -----\n'
  fi
elif [[ "$1" == "exec" && "$*" == *"create-bucket"* ]]; then
  [[ "${MOCK_BUCKET_CREATE_FAIL:-false}" == "true" ]] && exit 1
  owner=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "--owner" ]]; then owner="$2"; break; fi
    shift
  done
  printf '%s\n' "$owner" > "${MOCK_LOG_DIR}/bucket-owner"
  exit 0
elif [[ "$1" == "exec" && "$*" == *"change-bucket-owner"* ]]; then
  owner=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-o" ]]; then owner="$2"; break; fi
    shift
  done
  printf '%s\n' "$owner" > "${MOCK_LOG_DIR}/bucket-owner"
  exit 0
elif [[ "$1" == "exec" && "$*" == *"mongosh"* ]]; then
  printf '1\n'
elif [[ "$1" == "run" && "$*" == *"get-bucket-policy"* ]]; then
  if [[ "${MOCK_BUCKET_POLICY_EXISTS:-}" == "true" || -f "${MOCK_LOG_DIR}/bucket-policy" ]]; then
    printf '%s\n' '{"success":true,"Policy":"{\"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"PublicRead\",\"Effect\":\"Allow\",\"Principal\":\"*\",\"Action\":[\"s3:GetObject\"],\"Resource\":[\"arn:aws:s3:::remote-falcon-images/*\"]},{\"Sid\":\"AppAccessUserOnly\",\"Effect\":\"Allow\",\"Principal\":{\"AWS\":\"123456\"},\"Action\":[\"s3:PutObject\",\"s3:DeleteObject\",\"s3:ListBucket\"],\"Resource\":[\"arn:aws:s3:::remote-falcon-images\",\"arn:aws:s3:::remote-falcon-images/*\"]}]}"}'
    exit 0
  else
    exit 1
  fi
elif [[ "$1" == "run" && "$*" == *"put-bucket-policy"* ]]; then
  touch "${MOCK_LOG_DIR}/bucket-policy"
  exit 0
elif [[ "$1" == "run" && "$*" == *"s3 ls"* ]]; then
  printf '%s' "${MOCK_S3_LS_OUTPUT:-}"
else
  exit 0
fi
MOCK

  cat > "$bin/mv" <<'MOCK'
#!/usr/bin/env bash
if [[ "${MOCK_MV_FAIL:-}" == "true" ]]; then
  exit 1
fi
exec /bin/mv "$@"
MOCK

  chmod +x "$bin"/*
  printf '%s\n' "$bin"
}

with_mocks() {
  local ws="$1"
  local bin
  bin="$(install_mocks "$ws")"
  export MOCK_LOG_DIR="$ws/mock-log"
  export PATH="$bin:$PATH"
  mkdir -p "$MOCK_LOG_DIR"
}

test_bash_syntax() {
  local scripts=(
    configure-rf.sh
    health_check.sh
    install.sh
    mongo_init.sh
    run_workflow.sh
    setup_cloudflare.sh
    shared_functions.sh
    sync_repo_secrets.sh
    update_containers.sh
    update_scripts.sh
    upgrade_installation.sh
    versitygw_init.sh
  )

  local script
  for script in "${scripts[@]}"; do
    bash -n "$ROOT_DIR/$script" || return 1
  done
}

test_shared_functions() {
  local ws
  ws="$(make_workspace)"

  (
    cd "$ws" || exit 1
    source ./shared_functions.sh
    parse_env

    [[ "${existing_env_vars[DOMAIN]}" == "example.com" ]] || exit 1
    [[ "${MONGO_URI}" == 'mongodb://${MONGO_APP_USERNAME}:${MONGO_APP_PASSWORD}@mongo:27017/remote-falcon?authSource=remote-falcon' ]] || exit 1
    select_mongo_query_credentials
    [[ "$MONGO_QUERY_USERNAME" == rfapp && "$MONGO_QUERY_AUTH_DATABASE" == remote-falcon ]] || exit 1
    MONGO_APP_PASSWORD=change-me
    select_mongo_query_credentials
    [[ "$MONGO_QUERY_USERNAME" == rfuser && "$MONGO_QUERY_AUTH_DATABASE" == admin ]] || exit 1

    REPO="owner/repo"
    GITHUB_PAT="ghp_test"
    update_compose_image_path
    grep -Fq 'ghcr.io/${REPO}/external-api:' "$COMPOSE_FILE" || exit 1

    REPO="username/repo"
    GITHUB_PAT=""
    update_compose_image_path
    ! grep -Fq 'ghcr.io/${REPO}/external-api:' "$COMPOSE_FILE" || exit 1
    grep -Fq 'ghcr.io/${RF_BACKEND_IMAGE_REPO:-ne0n09/cloudflared-remotefalcon}/external-api:' "$COMPOSE_FILE" || exit 1
    grep -Eq '^[[:space:]]*image: ui:' "$COMPOSE_FILE" || exit 1

    replace_compose_tag external-api 1234567890abcdef1234567890abcdef12345678
    grep -Eq 'external-api:1234567' "$COMPOSE_FILE" || exit 1
    grep -Fq 'github.com/Remote-Falcon/remote-falcon-platform.git#1234567890abcdef1234567890abcdef12345678' "$COMPOSE_FILE" || exit 1
    grep -Fq 'dockerfile: apps/external-api/${DOCKERFILE}' "$COMPOSE_FILE" || exit 1

    replace_compose_tag ui fedcba0987654321fedcba0987654321fedcba09
    grep -Eq 'ui:fedcba0' "$COMPOSE_FILE" || exit 1
    grep -Fq 'github.com/Remote-Falcon/remote-falcon-platform.git#fedcba0987654321fedcba0987654321fedcba09:apps/ui' "$COMPOSE_FILE" || exit 1
    grep -Fq "# 'ui' will always use Dockerfile and never Dockerfile.dev" "$COMPOSE_FILE" || exit 1

    uname() { printf 'aarch64\n'; }
    is_arm_cpu || exit 1
    is_arm64_cpu || exit 1
    public_backend_images_supported || exit 1
    uname() { printf 'x86_64\n'; }
    ! is_arm_cpu || exit 1
    ! is_arm64_cpu || exit 1
    is_amd64_cpu || exit 1
    public_backend_images_supported || exit 1
    RF_CPU_FLAGS_OVERRIDE="sse sse2 avx avx2"
    cpu_supports_avx || exit 1
    ! mongo_requires_no_avx_pin || exit 1
    RF_CPU_FLAGS_OVERRIDE="sse sse2"
    ! cpu_supports_avx || exit 1
    mongo_requires_no_avx_pin || exit 1
    uname() { printf 'aarch64\n'; }
    ! mongo_requires_no_avx_pin || exit 1
    uname() { printf 'i686\n'; }
    ! is_amd64_cpu || exit 1
    ! public_backend_images_supported || exit 1
    unset RF_CPU_FLAGS_OVERRIDE

    memory_check() { return 1; }
    REPO="username/repo"
    GITHUB_PAT=""
    DOCKERFILE="Dockerfile"
    select_dockerfile_for_host
    [[ "$DOCKERFILE" == "Dockerfile.dev" ]] || exit 1

    REPO="owner/repo"
    GITHUB_PAT="ghp_abcdefghijklmnopqrstuvwxyzABCDEFGHIJ"
    DOCKERFILE="Dockerfile"
    select_dockerfile_for_host
    [[ "$DOCKERFILE" == "Dockerfile" ]] || exit 1

    check_tag_format external-api 123abcd || exit 1
    ! check_tag_format external-api latest || exit 1
  )
}

test_get_current_version() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"

  (
    cd "$ws" || exit 1
    source ./shared_functions.sh
    [[ "$(get_current_version external-api)" == "abc1234" ]]
  )
}

test_sync_repo_secrets() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  sed -i 's|^REPO=.*|REPO=test-owner/test-repo|' "$ws/remotefalcon/.env"
  sed -i 's|^GITHUB_PAT=.*|GITHUB_PAT=ghp_test|' "$ws/remotefalcon/.env"

  (
    cd "$ws" || exit 1
    ./sync_repo_secrets.sh
  ) || return 1

  assert_file_contains "$ws/mock-log/gh-secrets.log" '^secret CONTROL_PANEL_API=https://example.com/remote-falcon-control-panel'
  assert_file_contains "$ws/mock-log/gh-secrets.log" '^secret VIEWER_API=https://example.com/remote-falcon-viewer'
  assert_file_contains "$ws/mock-log/gh-secrets.log" '^secret MONGO_URI=mongodb://rfapp:rfapppass@mongo:27017/remote-falcon\?authSource=remote-falcon'
  assert_file_contains "$ws/mock-log/gh-secrets.log" '^secret POSTHOG_CLI_API_KEY=posthog-cli-key'
}

test_run_workflow() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="external-api ui plugins-api viewer control-panel cloudflared nginx mongo versitygw"
  sed -i 's|^REPO=.*|REPO=test-owner/test-repo|' "$ws/remotefalcon/.env"
  sed -i 's|^GITHUB_PAT=.*|GITHUB_PAT=ghp_test|' "$ws/remotefalcon/.env"

  (
    cd "$ws" || exit 1
    ./run_workflow.sh external-api=abcdef1
  ) || return 1

  assert_file_contains "$ws/mock-log/commands.log" 'gh workflow run build.yml -R test-owner/test-repo -F service=external-api -F ref=abcdef1234567890abcdef1234567890abcdef12'
  assert_file_contains "$ws/mock-log/commands.log" 'gh api --method PUT repos/test-owner/test-repo/contents/\.github/workflows/build.yml'
  assert_file_contains "$ws/remotefalcon/compose.yaml" 'external-api:abcdef1'
  assert_file_contains "$ws/mock-log/commands.log" 'docker compose -f .*/remotefalcon/compose.yaml pull external-api'
  assert_file_contains "$ws/mock-log/commands.log" 'docker compose -f .*/remotefalcon/compose.yaml up -d --no-deps --force-recreate external-api'
  assert_file_not_contains "$ws/mock-log/commands.log" 'force-recreate.*mongo'
}

test_run_workflow_multi_service_pinned() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="external-api ui plugins-api viewer control-panel cloudflared nginx mongo versitygw"
  sed -i 's|^REPO=.*|REPO=test-owner/test-repo|' "$ws/remotefalcon/.env"
  sed -i 's|^GITHUB_PAT=.*|GITHUB_PAT=ghp_test|' "$ws/remotefalcon/.env"

  (
    cd "$ws" || exit 1
    ./run_workflow.sh external-api=6a96bdf ui=f781ef4 control-panel=1537f5e plugins-api=40c5cdf viewer=d451653
  ) || return 1

  assert_file_contains "$ws/mock-log/commands.log" 'gh workflow run build.yml -R test-owner/test-repo -F service=all -F ref=main'
  assert_file_contains "$ws/mock-log/commands.log" '-F external-api=6a96bdf111111111111111111111111111111111'
  assert_file_contains "$ws/mock-log/commands.log" '-F ui=f781ef4222222222222222222222222222222222'
  assert_file_contains "$ws/mock-log/commands.log" '-F control-panel=1537f5e333333333333333333333333333333333'
  assert_file_contains "$ws/mock-log/commands.log" '-F plugins-api=40c5cdf444444444444444444444444444444444'
  assert_file_contains "$ws/mock-log/commands.log" '-F viewer=d451653555555555555555555555555555555555'

  assert_file_contains "$ws/remotefalcon/compose.yaml" 'external-api:6a96bdf'
  assert_file_contains "$ws/remotefalcon/compose.yaml" 'ui:f781ef4'
  assert_file_contains "$ws/remotefalcon/compose.yaml" 'control-panel:1537f5e'
  assert_file_contains "$ws/remotefalcon/compose.yaml" 'plugins-api:40c5cdf'
  assert_file_contains "$ws/remotefalcon/compose.yaml" 'viewer:d451653'
}

test_run_workflow_no_args() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="external-api ui plugins-api viewer control-panel cloudflared nginx mongo versitygw"
  sed -i 's|^REPO=.*|REPO=test-owner/test-repo|' "$ws/remotefalcon/.env"
  sed -i 's|^GITHUB_PAT=.*|GITHUB_PAT=ghp_test|' "$ws/remotefalcon/.env"

  (
    cd "$ws" || exit 1
    ./run_workflow.sh
  ) > "$ws/run-workflow.out" 2>&1 || return 1

  assert_file_contains "$ws/mock-log/commands.log" 'gh workflow run build.yml -R test-owner/test-repo -F service=all -F ref=main'
  assert_file_not_contains "$ws/run-workflow.out" 'Updating compose.yaml tags for explicitly requested commits'
}

test_run_workflow_invalid_argument() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="versitygw cloudflared"
  sed -i 's|^REPO=.*|REPO=test-owner/test-repo|' "$ws/remotefalcon/.env"
  sed -i 's|^GITHUB_PAT=.*|GITHUB_PAT=ghp_test|' "$ws/remotefalcon/.env"

  (
    cd "$ws" || exit 1
    ./run_workflow.sh bad-service=abcdef1
  ) > "$ws/run-workflow-invalid.out" 2>&1 && return 1

  assert_file_contains "$ws/run-workflow-invalid.out" 'Invalid argument: bad-service=abcdef1'
  assert_file_not_contains "$ws/mock-log/commands.log" 'gh workflow run'
}

test_run_workflow_rolls_back_failed_deploy() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="mongo nginx cloudflared versitygw"
  export MOCK_OLD_IMAGE_ID="sha256:oldimage"
  export MOCK_OLD_IMAGE_REF="ghcr.io/test-owner/test-repo/external-api:oldtag"
  sed -i 's|^REPO=.*|REPO=test-owner/test-repo|' "$ws/remotefalcon/.env"
  sed -i 's|^GITHUB_PAT=.*|GITHUB_PAT=ghp_test|' "$ws/remotefalcon/.env"
  cp "$ws/remotefalcon/compose.yaml" "$ws/previous-compose.yaml"

  if (cd "$ws" && ./run_workflow.sh external-api=abcdef1) > "$ws/failed-deploy.out" 2>&1; then
    echo "Expected failed deployment to return nonzero"
    return 1
  fi
  cmp "$ws/previous-compose.yaml" "$ws/remotefalcon/compose.yaml" || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'docker image tag rf-rollback-external-api:.* ghcr.io/test-owner/test-repo/external-api:oldtag'
  assert_file_contains "$ws/failed-deploy.out" 'Restoring prior Compose file and images'
}

test_print_env_redacts_secrets() {
  local ws
  ws="$(make_workspace)"
  (
    source "$ws/shared_functions.sh"
    parse_env "$ws/remotefalcon/.env"
    print_env
  ) > "$ws/printed-env.out" || return 1
  assert_file_contains "$ws/printed-env.out" 'TUNNEL_TOKEN.*\[redacted\]'
  assert_file_not_contains "$ws/printed-env.out" 'old-token'
}

test_health_check_missing_env_fails() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  rm "$ws/remotefalcon/.env"
  if (cd "$ws" && ./health_check.sh 0s) > "$ws/health-missing.out" 2>&1; then
    echo "Expected missing .env to return nonzero"
    return 1
  fi
}

test_health_check_passes_compose_env_file() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  (
    cd "$ws" || exit 1
    unset MONGO_APP_USERNAME MONGO_APP_PASSWORD
    export MOCK_EXPECT_COMPOSE_ENV_FILE="$ws/remotefalcon/.env"
    export MOCK_RUNNING_SERVICES="nginx plugins-api"
    ./health_check.sh 0s nginx && ./health_check.sh 0s plugins-api
  ) > "$ws/health-compose.out" 2>&1 || return 1
  assert_file_not_contains "$ws/health-compose.out" 'MONGO_APP_USERNAME.*variable is not set' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'docker compose -f .*/remotefalcon/compose.yaml --env-file .*/remotefalcon/\.env ps --services'
}

test_targeted_health_check() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="plugins-api"
  (cd "$ws" && ./health_check.sh 0s plugins-api) > "$ws/target.out" 2>&1 || return 1
  assert_file_contains "$ws/target.out" 'plugins-api health checks passed' || return 1
  assert_file_not_contains "$ws/mock-log/commands.log" 'docker (logs.* (mongo|viewer|control-panel)|exec|run)' || return 1
  if (cd "$ws" && ./health_check.sh 0s nonexistent) > /dev/null 2>&1; then return 1; fi
  export MOCK_RUNNING_SERVICES=""
  if (cd "$ws" && ./health_check.sh 0s plugins-api) > /dev/null 2>&1; then return 1; fi
}

test_quarkus_environment_migration() {
  local ws
  ws="$(make_workspace)"
  sed -i '/QUARKUS_MONGODB_CONNECTION_STRING=/d' "$ws/remotefalcon/compose.yaml"
  sed -i 's|^      - MONGO_URI=.*|      - MONGO_URI=${MONGO_URI}|' "$ws/remotefalcon/compose.yaml"
  (
    source "$ws/shared_functions.sh"
    ensure_quarkus_mongo_environment plugins-api || exit 1
    cp "$COMPOSE_FILE" "$ws/once.yaml"
    ensure_quarkus_mongo_environment plugins-api || exit 1
    cmp "$COMPOSE_FILE" "$ws/once.yaml" || exit 1
    [[ $(grep -c 'QUARKUS_MONGODB_CONNECTION_STRING=' "$COMPOSE_FILE") == 1 ]] || exit 1
    assert_file_contains "$COMPOSE_FILE" 'QUARKUS_MONGODB_CONNECTION_STRING=mongodb://\$\{MONGO_APP_USERNAME\}' || exit 1
    sed -i 's|^MONGO_URI=.*|MONGO_URI=mongodb://custom-db:27018/custom|' "$ENV_FILE"
    ensure_quarkus_mongo_environment viewer || exit 1
    assert_file_contains "$COMPOSE_FILE" 'QUARKUS_MONGODB_CONNECTION_STRING=mongodb://custom-db:27018/custom'
  )
}

test_control_panel_environment_migration() {
  local ws
  ws="$(make_workspace)"
  sed -i '/- DOMAIN=${DOMAIN}/d; s|- IMAGES_CDN_ENDPOINT=.*|- IMAGES_CDN_ENDPOINT=${IMAGES_CDN_ENDPOINT}|' "$ws/remotefalcon/compose.yaml"
  (
    source "$ws/shared_functions.sh"
    ensure_service_runtime_environment control-panel || exit 1
    cp "$COMPOSE_FILE" "$ws/once.yaml"
    ensure_service_runtime_environment control-panel || exit 1
    cmp "$COMPOSE_FILE" "$ws/once.yaml" || exit 1
    [[ $(grep -c -- '- DOMAIN=${DOMAIN}' "$COMPOSE_FILE") == 1 ]] || exit 1
    [[ $(grep -c -- '- IMAGES_CDN_ENDPOINT=https://${DOMAIN}/${IMAGES_S3_BUCKET}' "$COMPOSE_FILE") == 1 ]]
  )
}

test_update_targeted_health_and_rollback() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="plugins-api"
  export MOCK_OLD_IMAGE_ID="sha256:oldimage"
  export MOCK_OLD_IMAGE_REF="plugins-api:oldtag"
  sed '/^# ========== Main update logic ==========/,$d' "$ws/update_containers.sh" > "$ws/update-functions.sh"
  (
    source "$ws/update-functions.sh"
    perform_update plugins-api abcdef1 ""
  ) > "$ws/update-target.out" 2>&1 || return 1
  assert_file_contains "$ws/update-target.out" 'plugins-api health checks passed' || return 1
  assert_file_contains "$ws/update-target.out" 'Checking plugins-api' || return 1
  [[ $(grep -c 'Running health check script' "$ws/update-target.out") == 1 ]] || return 1
  assert_file_not_contains "$ws/mock-log/commands.log" 'docker logs.* (viewer|mongo|nginx)' || return 1
  cp "$ws/remotefalcon/compose.yaml" "$ws/before-failure.yaml"
  export MOCK_HTTP_CODE=503
  if (
    source "$ws/update-functions.sh"
    perform_update plugins-api badbeef ""
  ) > "$ws/update-failed.out" 2>&1; then return 1; fi
  cmp "$ws/before-failure.yaml" "$ws/remotefalcon/compose.yaml" || return 1
  assert_file_contains "$ws/update-failed.out" 'Restored plugins-api is still unhealthy' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'up -d --no-deps --force-recreate plugins-api'

  unset MOCK_HTTP_CODE
  export MOCK_RUNNING_SERVICES="versitygw"
  (
    source "$ws/update-functions.sh"
    versitygw_init() { printf 'versitygw-initialized\n'; }
    wait_for_service_deployment() { printf 'deployment-health-checked\n'; }
    perform_update versitygw v1.10.0 ""
  ) > "$ws/versity-update.out" 2>&1 || return 1
  assert_file_contains "$ws/versity-update.out" 'Initializing VersityGW storage before its deployment check' || return 1
  [[ $(grep -n 'versitygw-initialized' "$ws/versity-update.out" | cut -d: -f1) -lt \
     $(grep -n 'deployment-health-checked' "$ws/versity-update.out" | cut -d: -f1) ]] || return 1

  (
    source "$ws/update-functions.sh"
    DEFER_VERSITYGW_INIT=true
    versitygw_init() { printf 'versitygw-initialized\n'; }
    wait_for_service_deployment() { printf 'deployment-check-mode:%s\n' "${2-<unset>}"; }
    perform_update versitygw v1.11.0 ""
  ) > "$ws/versity-deferred-update.out" 2>&1 || return 1
  assert_file_contains "$ws/versity-deferred-update.out" 'Deferring VersityGW credential and bucket initialization' || return 1
  assert_file_not_contains "$ws/versity-deferred-update.out" 'versitygw-initialized' || return 1
  assert_file_contains "$ws/versity-deferred-update.out" '^deployment-check-mode:$'
}

test_health_check_uses_recent_logs() {
  assert_file_contains "$ROOT_DIR/health_check.sh" 'docker logs --since "\$\{HEALTH_LOG_SINCE:-10m\}"'
  assert_file_contains "$ROOT_DIR/health_check.sh" 'mktemp -d "\$\{TMPDIR:-/tmp\}/remote-falcon-health\.XXXXXX"'
  assert_file_not_contains "$ROOT_DIR/health_check.sh" '="/tmp/(http_code|curl_response|curl_error\.log)"'
  assert_file_not_contains "$ROOT_DIR/health_check.sh" 'docker logs control-panel'
}

test_health_check_detects_unknown_s3_access_key() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"

  if (
    cd "$ws" || exit 1
    MOCK_RUNNING_SERVICES="control-panel" \
    MOCK_CONTROL_PANEL_LOGS='2026-09-28T03:22:27.265Z ERROR software.amazon.awssdk.services.s3.model.S3Exception: The AWS Access Key Id you provided does not exist in our records. (Service: S3, Status Code: 403)' \
      ./health_check.sh 0s control-panel
  ) > "$ws/unknown-s3-key.out" 2>&1; then
    echo "Expected an unknown VersityGW access key to fail the health check"
    return 1
  fi

  assert_file_contains "$ws/unknown-s3-key.out" 'VersityGW does not recognize the S3 access key used by control-panel' || return 1
  assert_file_contains "$ws/unknown-s3-key.out" 'Run ./versitygw_init.sh' || return 1
  assert_file_contains "$ws/unknown-s3-key.out" 'force-recreate control-panel' || return 1
  assert_file_contains "$ws/unknown-s3-key.out" 'The AWS Access Key Id you provided does not exist in our records' || return 1
}

test_update_containers_dry_run() {
  local ws output
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES=""

  (
    cd "$ws" || exit 1
    ./update_containers.sh external-api dry-run
  ) > "$ws/update.out" 2>&1 || return 1

  output="$(cat "$ws/update.out")"
  [[ "$output" == *"Dry-run:"* ]] || {
    echo "$output"
    return 1
  }
  [[ "$output" == *"external-api"* ]] || return 1
}

test_update_containers_rejects_full_tmp() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"

  if (
    export MOCK_TMP_FULL=true
    cd "$ws" || exit 1
    ./update_containers.sh external-api dry-run
  ) > "$ws/update-full-tmp.out" 2>&1; then
    echo "Expected update_containers.sh to fail when /tmp is full"
    return 1
  fi

  assert_file_contains "$ws/update-full-tmp.out" '/tmp is full \(100% used\)' || return 1
  assert_file_contains "$ws/update-full-tmp.out" 'sudo du -xhd1 /tmp \| sort -h' || return 1
  assert_file_contains "$ws/update-full-tmp.out" 'sudo lsof \+L1 /tmp' || return 1
  assert_file_contains "$ws/update-full-tmp.out" 'df -h /tmp' || return 1
  [[ ! -s "$ws/mock-log/commands.log" ]]
}

test_update_containers_repairs_mongo_env_order() {
  local ws env_file backup
  ws="$(make_workspace)"
  with_mocks "$ws"
  env_file="$ws/remotefalcon/.env"
  cp "$env_file" "$ws/expected.env" || return 1
  { sed '/^MONGO_APP_\(USERNAME\|PASSWORD\)=/d' "$ws/expected.env"
    sed -n '/^MONGO_APP_\(USERNAME\|PASSWORD\)=/p' "$ws/expected.env"
  } > "$env_file"
  cp "$env_file" "$ws/before.env" || return 1

  (cd "$ws" && ./update_containers.sh external-api dry-run) > "$ws/dry-run.out" 2>&1 || return 1
  cmp "$ws/before.env" "$env_file" || return 1
  (cd "$ws" && ./update_containers.sh external-api interactive < /dev/null) > "$ws/update.out" 2>&1 || return 1
  cmp "$ws/expected.env" "$env_file" || return 1
  backup=$(find "$ws/remotefalcon-backups" -name '.env.before-mongo-order.*' -print -quit)
  [[ -n "$backup" ]] && cmp "$ws/before.env" "$backup"
}

test_infrastructure_updates_pull_published_images() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  sed '/^# ========== Main update logic ==========/,$d' "$ws/update_containers.sh" > "$ws/update-functions.sh"

  (
    source "$ws/update-functions.sh"
    prepare_service_image mongo
    prepare_service_image versitygw
  ) > "$ws/infrastructure-images.out" 2>&1 || return 1

  assert_file_contains "$ws/infrastructure-images.out" 'Pulling the published mongo image' || return 1
  assert_file_contains "$ws/infrastructure-images.out" 'Pulling the published versitygw image' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'pull mongo' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'pull versitygw' || return 1
  assert_file_not_contains "$ws/mock-log/commands.log" 'build (mongo|versitygw)'
}

test_ui_build_memory_uses_guest_visible_total() {
  local ws
  ws="$(make_workspace)"

  (
    source "$ws/shared_functions.sh"
    RF_UI_BUILD_MEMORY_KIB_OVERRIDE=903052
    ! check_ui_build_memory
  ) > "$ws/low-ui-memory.out" 2>&1 || return 1
  assert_file_contains "$ws/low-ui-memory.out" 'only 881 MiB is visible' || return 1
  assert_file_contains "$ws/low-ui-memory.out" 'temporarily raise the VM.*minimum memory' || return 1

  (
    source "$ws/shared_functions.sh"
    RF_UI_BUILD_MEMORY_KIB_OVERRIDE=4194304
    check_ui_build_memory
  ) || return 1
}

test_public_applications_deploy_as_a_coordinated_group() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export RF_UI_BUILD_MEMORY_KIB_OVERRIDE=4194304
  export MOCK_RUNNING_SERVICES="plugins-api control-panel viewer ui external-api"
  export MOCK_OLD_IMAGE_ID="sha256:oldimage"
  export MOCK_OLD_IMAGE_REF="application:oldtag"
  sed '/^# ========== Main update logic ==========/,$d' "$ws/update_containers.sh" > "$ws/update-functions.sh"

  (
    source "$ws/update-functions.sh"
    PUBLIC_BACKEND_RELEASE_SHA=abcdef1234567890abcdef1234567890abcdef12
    MODE=dry-run
    check_coordinated_public_application_update
  ) > "$ws/coordinated-dry-run.out" 2>&1 || return 1
  assert_file_contains "$ws/coordinated-dry-run.out" 'would pull four backends, build ui, and restart all five services together' || return 1

  (
    source "$ws/update-functions.sh"
    perform_coordinated_public_application_update abcdef1234567890abcdef1234567890abcdef12
  ) > "$ws/coordinated-applications.out" 2>&1 || return 1

  assert_file_contains "$ws/coordinated-applications.out" 'Pulling all four coordinated public backend images' || return 1
  assert_file_contains "$ws/coordinated-applications.out" 'Building ui locally from the same abcdef1 platform commit' || return 1
  assert_file_contains "$ws/coordinated-applications.out" 'Restarting all five Remote Falcon application services together' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'pull plugins-api control-panel viewer external-api' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'build ui' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'up -d --no-deps plugins-api control-panel viewer ui external-api' || return 1
  assert_file_not_contains "$ws/mock-log/commands.log" 'build (plugins-api|control-panel|viewer|external-api)' || return 1
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'check_coordinated_public_application_update \|\| exit 1' || return 1

  cp "$ws/remotefalcon/compose.yaml" "$ws/before-coordinated-failure.yaml"
  export MOCK_HTTP_CODE=503
  if (
    source "$ws/update-functions.sh"
    perform_coordinated_public_application_update badbeef1234567890abcdef1234567890abcdef12
  ) > "$ws/coordinated-failure.out" 2>&1; then
    echo "Expected the coordinated application deployment to fail its health check"
    return 1
  fi
  unset MOCK_HTTP_CODE
  cmp "$ws/before-coordinated-failure.yaml" "$ws/remotefalcon/compose.yaml" || return 1
  assert_file_contains "$ws/coordinated-failure.out" 'restoring all five previous images' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'up -d --no-deps --force-recreate plugins-api control-panel viewer ui external-api'

  : > "$ws/mock-log/commands.log"
  (
    source "$ws/update-functions.sh"
    FRESH_INSTALL_MODE=true
    wait_for_service_deployment() {
      printf 'fresh-check:%s:%s\n' "$1" "${2-unset}"
      [[ -z "${2-}" ]]
    }
    perform_coordinated_public_application_update feed1231234567890abcdef1234567890abcdef12
  ) > "$ws/coordinated-fresh.out" 2>&1 || return 1
  assert_file_contains "$ws/coordinated-fresh.out" 'fresh-check:control-panel:' || return 1
  assert_file_not_contains "$ws/coordinated-fresh.out" 'fresh-check:control-panel:health' || return 1

  cp "$ws/remotefalcon/compose.yaml" "$ws/before-fresh-failure.yaml"
  : > "$ws/mock-log/commands.log"
  if (
    source "$ws/update-functions.sh"
    FRESH_INSTALL_MODE=true
    wait_for_service_deployment() { return 1; }
    perform_coordinated_public_application_update fail1231234567890abcdef1234567890abcdef12
  ) > "$ws/coordinated-fresh-failure.out" 2>&1; then
    echo "Expected the fresh coordinated deployment to fail its container check"
    return 1
  fi
  if cmp -s "$ws/before-fresh-failure.yaml" "$ws/remotefalcon/compose.yaml"; then
    echo "Expected a failed fresh deployment to retain its selected Compose release"
    return 1
  fi
  assert_file_contains "$ws/coordinated-fresh-failure.out" 'No previous application deployment exists to restore' || return 1
  assert_file_not_contains "$ws/mock-log/commands.log" 'up -d --no-deps --force-recreate plugins-api control-panel viewer ui external-api'
}

test_public_images_use_platform_sha_without_migrated_env() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  sed '/^# ========== Main update logic ==========/,$d' "$ws/update_containers.sh" > "$ws/update-functions.sh"

  (
    cd "$ws" || exit 1
    source "$ws/update-functions.sh"
    RF_IMAGE_TAG_MODE=app
    REPO="username/repo"
    GITHUB_PAT=""
    [[ "$(get_latest_version plugins-api)" == "abcdef1234567890abcdef1234567890abcdef12" ]] || exit 1
    [[ "$(get_latest_version ui)" == "abcdef1234567890abcdef1234567890abcdef12" ]] || exit 1
  )
}

test_setup_cloudflare() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES=""

  (
    cd "$ws" || exit 1
    ./setup_cloudflare.sh -y --domain example.com --api-token cf-token
  ) || return 1

  assert_file_contains "$ws/remotefalcon/.env" '^DOMAIN=example.com$'
  assert_file_contains "$ws/remotefalcon/.env" '^TUNNEL_TOKEN=new-tunnel-token$'
  assert_file_contains "$ws/remotefalcon/tunnel_id.txt" '^tunnel-1$'
  assert_file_contains "$ws/remotefalcon/example.com_origin_cert.pem" 'mock certificate'
  assert_file_contains "$ws/remotefalcon/example.com_origin_key.pem" 'mock private key'
}

test_mongo_init_rotates_defaults_and_creates_app_user() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="mongo plugins-api control-panel viewer external-api"
  sed -i 's/^MONGO_INITDB_ROOT_USERNAME=.*/MONGO_INITDB_ROOT_USERNAME=root/' "$ws/remotefalcon/.env"
  sed -i 's/^MONGO_INITDB_ROOT_PASSWORD=.*/MONGO_INITDB_ROOT_PASSWORD=root/' "$ws/remotefalcon/.env"
  sed -i '/^MONGO_APP_\(USERNAME\|PASSWORD\)=/d' "$ws/remotefalcon/.env"

  (cd "$ws" && ./mongo_init.sh) || return 1

  assert_file_not_contains "$ws/remotefalcon/.env" '^MONGO_INITDB_ROOT_PASSWORD=root$' || return 1
  assert_file_not_contains "$ws/remotefalcon/.env" '^MONGO_APP_PASSWORD=change-me$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^MONGO_APP_USERNAME=remotefalcon$' || return 1
  awk '/^MONGO_APP_USERNAME=./ { user=1 } /^MONGO_APP_PASSWORD=./ { password=1 }
       /^MONGO_URI=/ { exit !(user && password) }' "$ws/remotefalcon/.env" || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^MONGO_URI=mongodb://\$\{MONGO_APP_USERNAME\}:\$\{MONGO_APP_PASSWORD\}@mongo:27017/remote-falcon\?authSource=remote-falcon$' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'RF_MONGO_APP_USERNAME=remotefalcon' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'RF_MONGO_NEW_ROOT_PASSWORD=' || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'up -d --force-recreate --no-deps plugins-api control-panel viewer external-api' || return 1
  [[ ! -f "$ws/remotefalcon/.mongo-root-rotation-pending" ]] || return 1
}

test_mongo_init_preserves_custom_root_password() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="mongo"
  sed -i 's/^MONGO_APP_PASSWORD=.*/MONGO_APP_PASSWORD=custom-app-password/' "$ws/remotefalcon/.env"

  (cd "$ws" && ./mongo_init.sh) || return 1

  assert_file_contains "$ws/remotefalcon/.env" '^MONGO_INITDB_ROOT_PASSWORD=rfpass$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^MONGO_APP_PASSWORD=custom-app-password$' || return 1
  assert_file_not_contains "$ws/mock-log/commands.log" 'RF_MONGO_NEW_ROOT_PASSWORD=' || return 1
}

test_mongo_init_recovers_interrupted_root_rotation() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="mongo"
  sed -i 's/^MONGO_INITDB_ROOT_USERNAME=.*/MONGO_INITDB_ROOT_USERNAME=root/' "$ws/remotefalcon/.env"
  sed -i 's/^MONGO_INITDB_ROOT_PASSWORD=.*/MONGO_INITDB_ROOT_PASSWORD=root/' "$ws/remotefalcon/.env"
  printf 'MONGO_INITDB_ROOT_USERNAME=root\nMONGO_INITDB_ROOT_PASSWORD=recovered-password\n' \
    > "$ws/remotefalcon/.mongo-root-rotation-pending"

  (cd "$ws" && ./mongo_init.sh) || return 1

  assert_file_contains "$ws/remotefalcon/.env" '^MONGO_INITDB_ROOT_PASSWORD=recovered-password$' || return 1
  [[ ! -f "$ws/remotefalcon/.mongo-root-rotation-pending" ]] || return 1
}

test_versitygw_init() {
  local ws existing_ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="versitygw"

  (
    cd "$ws" || exit 1
    ./versitygw_init.sh
  ) || return 1

  assert_file_not_contains "$ws/remotefalcon/.env" '^S3_ACCESS_KEY=123456$'
  assert_file_not_contains "$ws/remotefalcon/.env" '^S3_SECRET_KEY=123456$'
  assert_file_not_contains "$ws/remotefalcon/.env" '^S3_ROOT_USER=12345678$'
  assert_file_not_contains "$ws/remotefalcon/.env" '^S3_ROOT_PASSWORD=12345678$'
  assert_file_contains "$ws/mock-log/commands.log" 'create-user'
  assert_file_contains "$ws/mock-log/commands.log" 'create-bucket'
  assert_file_contains "$ws/mock-log/commands.log" 'put-bucket-policy'
  assert_file_contains "$ws/mock-log/commands.log" 'list-buckets'
  assert_file_not_contains "$ws/mock-log/commands.log" 'compose .* (rm|up).*control-panel'
  assert_file_contains "$ROOT_DIR/versitygw_init.sh" 'Control Panel was not already running with a matching pinned image tag'
  assert_file_contains "$ROOT_DIR/versitygw_init.sh" 'rf_compose up -d "\$CONTAINER_NAME"'
  assert_file_not_contains "$ROOT_DIR/versitygw_init.sh" 'docker compose -f "\$COMPOSE_FILE"'

  existing_ws="$(make_workspace)"
  with_mocks "$existing_ws"
  sed -i -E 's|(control-panel):latest|\1:abc1234|' "$existing_ws/remotefalcon/compose.yaml"
  export MOCK_RUNNING_SERVICES="versitygw control-panel"
  (
    cd "$existing_ws" || exit 1
    ./versitygw_init.sh
  ) || return 1
  assert_file_contains "$existing_ws/mock-log/commands.log" 'compose .* rm -f -s control-panel' || return 1
  assert_file_contains "$existing_ws/mock-log/commands.log" 'compose .* up -d control-panel'
}

test_versitygw_init_fails_when_bucket_creation_fails() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="versitygw"
  export MOCK_BUCKET_CREATE_FAIL=true

  if (cd "$ws" && ./versitygw_init.sh) > "$ws/versity-failure.out" 2>&1; then
    unset MOCK_BUCKET_CREATE_FAIL
    return 1
  fi
  unset MOCK_BUCKET_CREATE_FAIL
  assert_file_contains "$ws/versity-failure.out" "Failed to create bucket 'remote-falcon-images'"
}

test_minio_migration_preserves_source() {
  local ws legacy_path migrated_path
  ws="$(make_workspace)"
  with_mocks "$ws"
  legacy_path="$ws/legacy-minio"
  mkdir -p "$legacy_path"
  printf 'legacy object data\n' > "$legacy_path/object.bin"
  printf 'MINIO_PATH=%s\n' "$legacy_path" >> "$ws/remotefalcon/.env"
  export MOCK_RUNNING_SERVICES="versitygw"
  export MOCK_LEGACY_MINIO=true

  (
    cd "$ws" || exit 1
    ./versitygw_init.sh
  ) || return 1

  [[ ! -e "$legacy_path" ]] || return 1
  migrated_path=$(find "$ws" -maxdepth 1 -type d -name 'legacy-minio.migrated-*' -print -quit)
  [[ -n "$migrated_path" && -f "$migrated_path/object.bin" ]] || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'docker start remote-falcon-images.minio'
  assert_file_contains "$ws/mock-log/commands.log" 'docker network connect rf-network remote-falcon-images.minio'
  assert_file_contains "$ws/mock-log/commands.log" 'mc mirror --overwrite'
  assert_file_contains "$ws/mock-log/commands.log" 'mc --no-color diff'
  assert_file_contains "$ws/mock-log/commands.log" 'docker stop remote-falcon-images.minio'
  assert_file_not_contains "$ROOT_DIR/versitygw_init.sh" 'rm -rf.*MINIO'
  assert_file_not_contains "$ROOT_DIR/versitygw_init.sh" 'docker rm.*minio'
  unset MOCK_LEGACY_MINIO
}

test_minio_migration_recreates_missing_container() {
  local ws legacy_path migrated_path
  ws="$(make_workspace)"
  with_mocks "$ws"
  legacy_path="$ws/legacy-minio"
  mkdir -p "$legacy_path"
  printf 'legacy object data\n' > "$legacy_path/object.bin"
  cat >> "$ws/remotefalcon/.env" <<EOF
MINIO_PATH=$legacy_path
MINIO_ROOT_USER=legacy-user
MINIO_ROOT_PASSWORD=legacy-password
EOF
  export MOCK_RUNNING_SERVICES="versitygw"
  export MOCK_LEGACY_MINIO=true
  export MOCK_LEGACY_MINIO_MISSING=true
  export MOCK_MV_FAIL=true

  (
    cd "$ws" || exit 1
    ./versitygw_init.sh
  ) || return 1

  [[ ! -e "$legacy_path" ]] || return 1
  migrated_path=$(find "$ws" -maxdepth 1 -type d -name 'legacy-minio.migrated-*' -print -quit)
  [[ -n "$migrated_path" && -f "$migrated_path/object.bin" ]] || return 1
  assert_file_contains "$ws/mock-log/commands.log" 'docker run --rm -d --name remote-falcon-images.minio-migration-'
  assert_file_contains "$ws/mock-log/commands.log" '--network rf-network'
  assert_file_contains "$ws/mock-log/commands.log" '-v .*legacy-minio:/data coollabsio/minio:latest server /data'
  assert_file_contains "$ws/mock-log/commands.log" 'mc mirror --overwrite'
  assert_file_contains "$ws/mock-log/commands.log" 'mc --no-color diff'
  assert_file_contains "$ws/mock-log/commands.log" 'docker stop remote-falcon-images.minio-migration-'
  assert_file_contains "$ws/mock-log/commands.log" 'docker run --rm --entrypoint /bin/mv'
  unset MOCK_LEGACY_MINIO MOCK_LEGACY_MINIO_MISSING MOCK_MV_FAIL
}

test_minio_migration_preserves_volume_when_temporary_server_fails() {
  local ws legacy_path
  ws="$(make_workspace)"
  with_mocks "$ws"
  legacy_path="$ws/legacy-minio"
  mkdir -p "$legacy_path"
  printf 'legacy object data\n' > "$legacy_path/object.bin"
  cat >> "$ws/remotefalcon/.env" <<EOF
MINIO_PATH=$legacy_path
MINIO_ROOT_USER=legacy-user
MINIO_ROOT_PASSWORD=legacy-password
EOF
  export MOCK_RUNNING_SERVICES="versitygw"
  export MOCK_LEGACY_MINIO=true
  export MOCK_LEGACY_MINIO_MISSING=true
  export MOCK_MINIO_RUN_FAIL=true

  if (cd "$ws" && ./versitygw_init.sh) > "$ws/minio-failure.out" 2>&1; then
    unset MOCK_LEGACY_MINIO MOCK_LEGACY_MINIO_MISSING MOCK_MINIO_RUN_FAIL
    return 1
  fi

  [[ -f "$legacy_path/object.bin" ]] || return 1
  assert_file_contains "$ws/minio-failure.out" 'Could not start the temporary MinIO migration server'
  assert_file_contains "$ws/mock-log/commands.log" 'docker rm -f remote-falcon-images.minio-migration-'
  unset MOCK_LEGACY_MINIO MOCK_LEGACY_MINIO_MISSING MOCK_MINIO_RUN_FAIL
}

test_health_check_empty_s3_bucket() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="external-api ui plugins-api viewer control-panel cloudflared nginx mongo versitygw"
  export MOCK_BUCKET_EXISTS="true"
  export MOCK_BUCKET_POLICY_EXISTS="true"
  export MOCK_S3_LS_OUTPUT=""

  (
    cd "$ws" || exit 1
    ./health_check.sh 0s
  ) > "$ws/health.out" 2>&1 || true

  assert_file_contains "$ws/health.out" "No objects found in bucket 'remote-falcon-images'"
}

test_health_check_requires_s3_bucket() {
  local ws
  ws="$(make_workspace)"
  with_mocks "$ws"
  export MOCK_RUNNING_SERVICES="external-api ui plugins-api viewer control-panel cloudflared nginx mongo versitygw"
  export MOCK_BUCKET_EXISTS="false"
  export MOCK_BUCKET_POLICY_EXISTS="false"

  if (
    cd "$ws" || exit 1
    ./health_check.sh 0s
  ) > "$ws/health-missing-bucket.out" 2>&1; then
    return 1
  fi

  assert_file_contains "$ws/health-missing-bucket.out" "Bucket 'remote-falcon-images' not found"
  assert_file_not_contains "$ws/health-missing-bucket.out" "Checking bucket 'remote-falcon-images' object information"
}

test_configure_rf_help() {
  local ws
  ws="$(make_workspace)"

  (
    cd "$ws" || exit 1
    ./configure-rf.sh --help
  ) > "$ws/configure-help.out" 2>&1 || return 1

  assert_file_contains "$ws/configure-help.out" '^Usage: .*configure-rf.sh \[options\]'
  assert_file_contains "$ws/configure-help.out" '--non-interactive'
  assert_file_contains "$ws/configure-help.out" '--ui MODE'
  assert_file_contains "$ws/configure-help.out" '--plan, --dry-run'
  assert_file_contains "$ws/configure-help.out" '--validate-only'
  assert_file_contains "$ws/configure-help.out" '--rotate-jwt'
  assert_file_contains "$ws/configure-help.out" '--set KEY=VALUE'

  if (cd "$ws" && ./configure-rf.sh --not-a-real-option) > "$ws/configure-invalid.out" 2>&1; then
    return 1
  fi
  assert_file_contains "$ws/configure-invalid.out" '^Unknown option: --not-a-real-option$'
}

test_configure_existing_posthog_rebuild() {
  local ws
  ws="$(make_workspace)"
  (
    with_mocks "$ws"
    export MOCK_UI_RUNNING=true RF_UI_BUILD_MEMORY_KIB_OVERRIDE=4194304
    cd "$ws" || exit 1
    printf 'USER_JWT_KEY=%032d\nAUTO_VALIDATE_EMAIL=true\nSEQUENCE_LIMIT=5\n' 1 >> remotefalcon/.env
    sed -i 's/image: ui:latest/image: ui:057e444/; s/image: nginx:latest/image: nginx:1.31.10/' remotefalcon/compose.yaml
    cp remotefalcon/.env env.before
    cp remotefalcon/compose.yaml compose.before

    ./configure-rf.sh --rebuild-ui --plan > plan.out 2>&1 || exit 1
    grep -Fq 'Plan: rebuild UI for the PostHog relay' plan.out || exit 1
    printf 'n\n' | ./configure-rf.sh --rebuild-ui --ui plain > decline.out 2>&1 || exit 1
    grep -Fq 'PostHog relay rebuild skipped' decline.out || exit 1
    if MOCK_NGINX_IMAGE_REF=nginx:latest ./configure-rf.sh --rebuild-ui --yes > unpinned.out 2>&1; then
      exit 1
    fi
    grep -Fq 'requires pinned UI and Nginx images' unpinned.out || exit 1
    assert_file_not_contains mock-log/commands.log ' build ui$| nginx nginx -t$' || exit 1
    if printf 'y\n' | MOCK_UI_BUILD_FAIL=true ./configure-rf.sh --ui plain > fail.out 2>&1; then
      exit 1
    fi
    cmp compose.before remotefalcon/compose.yaml || exit 1
    assert_file_not_contains mock-log/commands.log ' up -d '

    if printf 'y\n' | MOCK_UI_RECREATE_FAIL=true ./configure-rf.sh --ui plain > recreate-fail.out 2>&1; then
      exit 1
    fi
    grep -Fq 'context: ./.posthog-ui-source/main/apps/ui' remotefalcon/compose.yaml || exit 1

    printf 'y\n' | ./configure-rf.sh --ui plain > retry.out 2>&1 || exit 1
    grep -Fq 'PostHog relay applied' retry.out || exit 1
    cmp env.before remotefalcon/.env || exit 1
    assert_file_contains mock-log/commands.log 'docker image inspect .*ui:057e444$' || exit 1
    assert_file_contains mock-log/commands.log ' up -d --no-deps --force-recreate --no-build --pull never ui nginx$' || exit 1

    printf 'n\nn\nn\n' | MOCK_RUNNING_UI_IMAGE=sha256:rebuilt-ui ./configure-rf.sh --ui plain > current.out 2>&1 || exit 1
    assert_file_contains current.out 'No \.env variables modified' || exit 1
    assert_file_not_contains current.out 'PostHog relay rebuild skipped'
  )
}

test_noninteractive_approval_is_explicit() {
  local ws result
  ws="$(make_workspace)"
  awk '/^read_masked_input\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/input-functions.sh"
  awk '/^get_input\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/input-functions.sh"
  awk '/^validate_variables\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/input-functions.sh"
  awk '/^ask_and_validate\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/input-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/input-functions.sh"
    declare -A OVERRIDES=()
    NON_INTERACTIVE=true
    ASSUME_YES=false
    UI_MODE=plain
    result=$(get_input 'Apply changes? (y/n)' 'n' 2>/dev/null)
    [[ "$result" == "n" ]] || exit 1
    ASSUME_YES=true
    result=$(get_input 'Apply changes? (y/n)' 'n' 2>/dev/null)
    [[ "$result" == "y" ]] || exit 1
    OVERRIDES[AUTO_VALIDATE_EMAIL]='not-a-boolean'
    AUTO_VALIDATE_EMAIL=true
    if result=$(ask_and_validate AUTO_VALIDATE_EMAIL 'Email validation:' "$AUTO_VALIDATE_EMAIL" 2>/dev/null); then
      exit 1
    fi
  )
}

test_tui_yesno_dialog_remains_visible() {
  local ws result
  ws="$(make_workspace)"
  awk '/^read_masked_input\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/input-functions.sh"
  awk '/^get_input\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/input-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/input-functions.sh"
    NON_INTERACTIVE=false
    UI_MODE=tui
    MAIN_PID="$$"
    whiptail() {
      printf 'visible-dialog'
      return 0
    }
    result=$(get_input 'Change the .env file variables? (y/n)' 'n' 2> "$ws/tui-screen.out")
    [[ "$result" == "y" ]] || exit 1
    grep -Fq 'visible-dialog' "$ws/tui-screen.out" || exit 1
  )
}

test_cloudflare_guidance_is_in_secure_token_prompt() {
  local ws
  ws="$(make_workspace)"
  awk '/^cloudflare_token_guidance\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/token-input-functions.sh"
  awk '/^is_secret_key\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/token-input-functions.sh"
  awk '/^read_masked_input\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/token-input-functions.sh"
  awk '/^get_input\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/token-input-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/token-input-functions.sh"
    declare -A CONFIG_SECRET=([CF_API_TOKEN]=true)
    NON_INTERACTIVE=false
    UI_MODE=tui
    MAIN_PID="$$"
    whiptail() {
      printf '%s\n' "$*" > "$ws/cloudflare-token-dialog.args"
      printf '%s' "${MOCK_TOKEN_INPUT-secret-token}" >&2
      return 0
    }
    result=$(get_input CF_API_TOKEN 'Paste your Cloudflare API token. Leave blank for manual setup:' '' 2> "$ws/cloudflare-token-screen.out")
    [[ "$result" == "secret-token" ]] || exit 1
    MOCK_TOKEN_INPUT=''
    result=$(get_input CF_API_TOKEN 'Paste your Cloudflare API token. Leave blank for manual setup:' 'existing-token' 2> "$ws/cloudflare-token-blank-screen.out")
    [[ -z "$result" ]] || exit 1
  ) || return 1

  assert_file_contains "$ws/cloudflare-token-dialog.args" '--title Cloudflare API token --passwordbox' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'https://dash.cloudflare.com/profile/api-tokens' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Account Settings.*Read' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Cloudflare Tunnel.*Edit' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Zone.*Zone.*Edit' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Zone.*DNS.*Edit' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'SSL and Certificates.*Edit' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'install/cloudflare/' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Create Custom Token' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Account Resources' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Zone Resources' || return 1
  assert_file_contains "$ws/cloudflare-token-dialog.args" 'Copy and paste the token below\. Input is hidden' || return 1
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" '^  show_cloudflare_token_help$'
}

test_tui_combines_summary_review_and_decisions() {
  local ws
  ws="$(make_workspace)"
  awk '/^configured_status\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/combined-tui-functions.sh"
  awk '/^summary_value\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/combined-tui-functions.sh"
  awk '/^optional_settings_summary\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/combined-tui-functions.sh"
  awk '/^prompt_optional_settings_update\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/combined-tui-functions.sh"
  awk '/^show_execution_plan\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/combined-tui-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/combined-tui-functions.sh"
    UI_MODE=tui
    MAIN_PID="$$"
    PLAN_ONLY=false
    ANY_SERVICE_RUNNING=false
    PENDING_DOCKER_INSTALL=false
    PENDING_DOCKER_GROUP=false
    PENDING_JQ_INSTALL=false
    PENDING_GH_INSTALL=false
    PENDING_CLOUDFLARE_SETUP=false
    PENDING_CERT_UPDATE=false
    ROTATE_JWT=false
    DOMAIN=example.com
    SEQUENCE_LIMIT=500
    SWAP_CP=false
    VIEWER_PAGE_SUBDOMAIN=''
    PROTOMAPS_API_KEY=''
    MAP_STYLE_LIGHT=''
    MAP_STYLE_DARK=''
    SOCIAL_META='configured'
    PUBLIC_POSTHOG_KEY=''
    GA_TRACKING_ID=1
    MIXPANEL_KEY=''
    SERVICES=(plugins-api control-panel viewer ui external-api nginx cloudflared mongo versitygw)
    declare -A PENDING_COMPOSE_TAGS=([plugins-api]=abcdef1)
    declare -A PENDING_COMPOSE_OLD_TAGS=([plugins-api]=latest)
    whiptail() {
      printf '%s\n---\n' "$*" >> "$ws/combined-tui.args"
      if [[ "$*" == *"--menu"* ]]; then
        printf 'do-not-apply' >&2
        return 0
      fi
      return 1
    }

    result=$(prompt_optional_settings_update)
    [[ "$result" == "n" ]] || exit 1
    if show_execution_plan false '  - Domain: old.example -> example.com' 'DOMAIN'; then
      exit 1
    fi
  ) || return 1

  assert_file_contains "$ws/combined-tui.args" '--title Step 2: Optional settings --defaultno --yesno' || return 1
  assert_file_contains "$ws/combined-tui.args" 'Sequence limit.*500' || return 1
  assert_file_contains "$ws/combined-tui.args" 'Update optional settings' || return 1
  assert_file_contains "$ws/combined-tui.args" '--title Review changes and execution plan --notags --menu' || return 1
  assert_file_contains "$ws/combined-tui.args" 'Choose an action with the Up/Down arrow keys, then press Enter' || return 1
  assert_file_contains "$ws/combined-tui.args" 'Apply the reviewed execution plan' || return 1
  assert_file_contains "$ws/combined-tui.args" 'choose Choose an action\.\.\. apply Apply the reviewed execution plan do-not-apply Do not apply changes' || return 1
  assert_file_contains "$ws/combined-tui.args" 'Check every container version, replace any latest tags in Compose with concrete versions, pull the four coordinated backend images, build the deployment-specific UI, and start the Remote Falcon stack' || return 1
  assert_file_contains "$ws/combined-tui.args" 'plugins-api: latest -> abcdef1' || return 1
  assert_file_not_contains "$ws/combined-tui.args" '--scrolltext|--msgbox' || return 1
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" 'show_tui_section "Review and apply"' || return 1
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'show_configuration_notice "Changes not applied"' || return 1
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '\[\[ "\$UI_MODE" != "tui" \]\]' || return 1
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'if \[\[ \$update_status -eq 3 \]\]'
}

test_tui_validation_errors_remain_visible() {
  local ws
  ws="$(make_workspace)"
  awk '/^validate_variables\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/validation-functions.sh"
  awk '/^ask_and_validate\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/validation-functions.sh"
  printf 'not-a-boolean\ntrue\n' > "$ws/answers"

  (
    source "$ws/shared_functions.sh"
    source "$ws/validation-functions.sh"
    NON_INTERACTIVE=false
    UI_MODE=tui
    MAIN_PID="$$"
    DEBUG_INPUT=false
    AUTO_VALIDATE_EMAIL=true
    get_input() {
      local answer
      answer=$(head -n 1 "$ws/answers")
      [[ -n "$answer" ]] || return 1
      tail -n +2 "$ws/answers" > "$ws/answers.next"
      mv "$ws/answers.next" "$ws/answers"
      printf '%s' "$answer"
    }
    whiptail() {
      printf 'visible-validation-error\n%s\n' "$*"
      return 0
    }
    result=$(ask_and_validate AUTO_VALIDATE_EMAIL 'Enable automatic email validation:' true 2> "$ws/validation-screen.out")
    [[ "$result" == "true" ]] || exit 1
    grep -Fq 'visible-validation-error' "$ws/validation-screen.out" || exit 1
    grep -Fq 'must be' "$ws/validation-screen.out" || exit 1
  )
}

test_execution_plan_numbers_only_present_actions() {
  local ws
  ws="$(make_workspace)"
  awk '/^show_execution_plan\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/execution-plan-function.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/execution-plan-function.sh"
    UI_MODE=tui
    MAIN_PID="$$"
    PLAN_ONLY=false
    ANY_SERVICE_RUNNING=false
    PENDING_DOCKER_INSTALL=false
    PENDING_DOCKER_GROUP=false
    PENDING_JQ_INSTALL=false
    PENDING_GH_INSTALL=false
    PENDING_CLOUDFLARE_SETUP=false
    PENDING_CERT_UPDATE=true
    ROTATE_JWT=false
    SERVICES=(plugins-api control-panel viewer ui external-api nginx cloudflared mongo versitygw)
    declare -A PENDING_COMPOSE_TAGS=()
    declare -A PENDING_COMPOSE_OLD_TAGS=()
    whiptail() {
      printf '%s\n' "$*" > "$ws/numbered-plan.out"
      printf 'do-not-apply' >&2
    }
    if show_execution_plan true '' 'DOMAIN'; then
      exit 1
    fi
  ) || return 1

  assert_file_contains "$ws/numbered-plan.out" '1\. Open the configured editor for the origin certificate and private key\.' || return 1
  assert_file_contains "$ws/numbered-plan.out" '2\. Back up, validate, and atomically replace \.env\.' || return 1
  assert_file_contains "$ws/numbered-plan.out" '3\. Initialize or preserve MongoDB root and application credentials\.' || return 1
  assert_file_contains "$ws/numbered-plan.out" '4\. Check every container version, replace any latest tags in Compose with concrete versions' || return 1
  assert_file_contains "$ws/numbered-plan.out" '5\. Initialize or preserve VersityGW credentials, bucket, and public policy, then run full health checks\.'
}

test_tui_cancel_stops_validated_input() {
  local ws
  ws="$(make_workspace)"
  awk '/^validate_variables\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/cancel-functions.sh"
  awk '/^ask_and_validate\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/cancel-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/cancel-functions.sh"
    NON_INTERACTIVE=false
    UI_MODE=tui
    DOMAIN=your_domain.com
    get_input() {
      return 130
    }
    whiptail() {
      printf '%s\n' "$*" >> "$ws/cancel-dialogs.out"
      return 0
    }

    set +e
    result=$(ask_and_validate DOMAIN 'Enter your domain:' "$DOMAIN" 2>/dev/null)
    status=$?
    set -e
    [[ $status -eq 130 ]] || exit 1
    [[ -z "$result" ]] || exit 1
    [[ ! -e "$ws/cancel-dialogs.out" ]]
  )
}

test_default_required_values_enter_configuration_directly() {
  local ws
  ws="$(make_workspace)"
  awk '/^configuration_requires_walkthrough\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/default-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/default-functions.sh"
    TUNNEL_TOKEN=cloudflare_token
    DOMAIN=your_domain.com
    USER_JWT_KEY=123456
    configuration_requires_walkthrough || exit 1

    TUNNEL_TOKEN=configured-tunnel-token
    DOMAIN=example.com
    USER_JWT_KEY=abcdefghijklmnopqrstuvwxyz123456
    if configuration_requires_walkthrough; then
      exit 1
    fi
  ) || return 1

  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'configuration_requires_walkthrough ||'
}

test_configure_tui_guidance_is_actionable() {
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Step 1: Required settings'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Step 2: Optional settings'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Cloudflare tunnel token'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'No changes will be made until approved at the end'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'cloudflared-remotefalcon/latest/'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'https://dash.cloudflare.com/profile/api-tokens'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'install/cloudflare/'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Cloudflare Tunnel.*Edit'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'SSL and Certificates.*Edit'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '^manual_origin_certificate_guidance\(\)'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'install/cloudflare/#manual-configuration'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Manual certificate entry will be added to the execution plan'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Nano will open twice'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'whiptail --title "\$TUI_PROMPT_TITLE" --msgbox'
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" 'Add manual certificate entry to the plan\? \(y/n\)'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Paste the origin certificate\. Ctrl\+X, y, and ENTER to save\.'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Paste the origin private key\. Ctrl\+X, y, and ENTER to save\.'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'whiptail --title "Origin private key" --msgbox'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'post-install/#swap-viewer-page-subdomain'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'whiptail --title "Review changes and execution plan" --notags --menu'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Apply the reviewed execution plan'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '"choose" "Choose an action\.\.\."'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Choose an action with the Up/Down arrow keys, then press Enter'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Select Apply or Do not apply before continuing'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'yesno_args\+=\(--defaultno\)'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Public AMD64/ARM64 images for 4 of the Remote Falcon containers will be pulled anonymously'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'NEWT_COLORS='
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'border=red,black'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'actbutton=white,red'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'TUI_PROMPT_TITLE="Step 2: Optional settings"'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'prompt_optional_settings_update'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Proposed \.env changes:'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Compose tag corrections \('
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '\$old_display -> \$new_display'
}

test_configure_preserves_legacy_viewer_key_and_rotates_user_key_only() {
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '^    \["USER_JWT_KEY"\]="\$USER_JWT_KEY"$'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'ROTATE_JWT.*true.*USER_JWT_KEY'
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" 'new_env_vars\["VIEWER_JWT_KEY"\]="\$\(openssl rand'
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" 'ROTATE_JWT.*true.*VIEWER_JWT_KEY'
  assert_file_not_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'VIEWER_JWT_KEY=\$\{VIEWER_JWT_KEY\}'
}

test_configure_atomic_env_writer() {
  local ws
  ws="$(make_workspace)"
  mkdir -p "$ws/bin"
  cat > "$ws/bin/docker" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
  chmod +x "$ws/bin/docker"
  awk '/^write_env_atomically\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/env-writer.sh"
  cat > "$ws/source.env" <<'ENV'
# preserved comment
SOCIAL_META=old
DUPLICATE=first
DUPLICATE=second
KEEP=unchanged
ENV
  : > "$ws/compose.yaml"

  (
    PATH="$ws/bin:$PATH"
    WORKING_DIR="$ws"
    ENV_FILE="$ws/source.env"
    COMPOSE_FILE="$ws/compose.yaml"
    RED='' NC=''
    original_keys=(SOCIAL_META DUPLICATE DUPLICATE KEEP)
    backup_file() { cp "$1" "$1.backup"; }
    source "$ws/env-writer.sh"
    declare -A proposed=(
      [SOCIAL_META]='value with & and | and \slashes'
      [DUPLICATE]='replacement'
      [NEW_VALUE]='new=value'
    )
    write_env_atomically proposed
    grep -Fxq '# preserved comment' "$ENV_FILE"
    grep -Fxq 'SOCIAL_META=value with & and | and \slashes' "$ENV_FILE"
    [[ $(grep -c '^DUPLICATE=' "$ENV_FILE") -eq 1 ]]
    grep -Fxq 'DUPLICATE=replacement' "$ENV_FILE"
    grep -Fxq 'KEEP=unchanged' "$ENV_FILE"
    grep -Fxq 'NEW_VALUE=new=value' "$ENV_FILE"
    [[ -f "$ENV_FILE.backup" ]]
  )
}

test_secret_input_displays_masked_progress() {
  local ws result
  ws="$(make_workspace)"
  awk '/^read_masked_input\(\)/,/^}/' "$ws/configure-rf.sh" > "$ws/input-functions.sh"
  awk '/^get_input\(\)/,/^}/' "$ws/configure-rf.sh" >> "$ws/input-functions.sh"

  (
    source "$ws/shared_functions.sh"
    source "$ws/input-functions.sh"
    NON_INTERACTIVE=false
    DEBUG_INPUT=false
    result=$(printf 'secret-token\n' | get_input TUNNEL_TOKEN 'Token:' '' 2> "$ws/masked-input.out")
    [[ "$result" == "secret-token" ]] || exit 1
    grep -Eq '\*{12}' "$ws/masked-input.out" || exit 1
    ! grep -Fq 'secret-token' "$ws/masked-input.out" || exit 1
  )
}

test_configure_rf_has_no_archived_updater() {
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" 'git clone "https://\$\{GITHUB_PAT\}'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'raw.githubusercontent.com/Ne0n09/cloudflared-remotefalcon/main/install.sh'
  assert_file_not_contains "$ROOT_DIR/configure-rf.sh" 'raw.githubusercontent.com/Ne0n09/cloudflared-remotefalcon/refs/heads/main/(shared_functions|update_containers)'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '^ensure_legacy_github_cli\(\)'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'REPO.*username/repo.*GITHUB_PAT'
  assert_file_not_contains "$ROOT_DIR/README.md" 'Docker Compose 5\.5\.1|September 18, 2026'
  assert_file_not_contains "$ROOT_DIR/README.md" '2\. \[GitHub\]'
  assert_file_not_contains "$ROOT_DIR/README.md" '\.gif\)'
  assert_file_not_contains "$ROOT_DIR/docs/about/scripts.md" '\.gif\)'
}

test_fresh_install_checks_each_deployed_service() {
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'wait_for_service_deployment "\$service_name"'
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'ps --services --filter status=running'
  assert_file_not_contains "$ROOT_DIR/update_containers.sh" '"\$HEALTH_CHECK_SCRIPT" 0s'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Container update failed. Aborting configuration.'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'RF_DEFER_VERSITYGW_INIT="\$defer_versitygw_init"'
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'DEFER_VERSITYGW_INIT="\$\{RF_DEFER_VERSITYGW_INIT:-false\}"'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Every fresh/no-running-container path must finish storage setup'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '^[[:space:]]+versitygw_init$'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '^[[:space:]]+run_configure_health_check$'
}

test_fresh_storage_is_initialized_and_required() {
  assert_file_contains "$ROOT_DIR/shared_functions.sh" 'The initializer is idempotent'
  assert_file_contains "$ROOT_DIR/shared_functions.sh" 'bash "\$SCRIPT_DIR/versitygw_init.sh"'
  assert_file_contains "$ROOT_DIR/health_check.sh" "Bucket.*not found.*versitygw_init.sh"
  assert_file_contains "$ROOT_DIR/health_check.sh" 'HEALTHY=false'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" './versitygw_init.sh && ./health_check.sh 0s'
}

test_noninteractive_mongo_upgrade_stays_on_current_major() {
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'MongoDB major upgrade.*will not be applied automatically'
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'replace_compose_tag "\$service_name" "\$LATEST_SAME_MAJOR"'
}

test_non_avx_mongo_is_pinned_before_start() {
  local ws
  ws="$(make_workspace)"
  sed '/^# ========== Main update logic ==========/,$d' "$ws/update_containers.sh" > "$ws/update-functions.sh"

  (
    cd "$ws" || exit 1
    source "$ws/update-functions.sh"
    uname() { printf 'x86_64\n'; }
    RF_CPU_FLAGS_OVERRIDE="sse sse2"
    prepare_mongo_cpu_compatibility
    [[ "$MONGO_NO_AVX_PIN_ACTIVE" == true ]] || exit 1
    [[ "$(get_current_compose_tag mongo)" == "4.4.29" ]] || exit 1

    replace_compose_tag mongo 4.0.28
    if prepare_mongo_cpu_compatibility; then exit 1; fi
    [[ "$(get_current_compose_tag mongo)" == "4.0.28" ]] || exit 1

    replace_compose_tag mongo 7.0.43
    if prepare_mongo_cpu_compatibility; then exit 1; fi
    [[ "$(get_current_compose_tag mongo)" == "7.0.43" ]] || exit 1
  ) > "$ws/mongo-pin.out" 2>&1 || return 1

  assert_file_contains "$ws/mongo-pin.out" 'does not expose AVX instructions' || return 1
  assert_file_contains "$ws/mongo-pin.out" 'pinned at 4\.4\.29' || return 1
  assert_file_contains "$ws/mongo-pin.out" 'direct automatic jump could make the database unusable' || return 1
  assert_file_contains "$ws/mongo-pin.out" 'automatic downgrade.*could make newer database files unusable' || return 1
  assert_file_contains "$ROOT_DIR/shared_functions.sh" 'newer MongoDB releases will not be offered' || return 1
}

test_current_platform_runtime_configuration() {
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'QUARKUS_MONGODB_CONNECTION_STRING=mongodb://\$\{MONGO_APP_USERNAME\}:\$\{MONGO_APP_PASSWORD\}@mongo:27017/remote-falcon\?authSource=remote-falcon'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'SPRING_DATA_MONGODB_URI=mongodb://\$\{MONGO_APP_USERNAME\}:\$\{MONGO_APP_PASSWORD\}@mongo:27017/remote-falcon\?authSource=remote-falcon'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'IMAGES_CDN_ENDPOINT=https://\$\{DOMAIN\}/\$\{IMAGES_S3_BUCKET\}'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'SELF_HOSTED=true'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Configuration completed with failed health checks.'
  ! grep -Rqs 'mongodb://root:root' "$ROOT_DIR"/*.sh || return 1
}

test_fresh_infrastructure_images_are_resolved_and_pinned() {
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'image: nginx:latest'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'image: cloudflare/cloudflared:latest'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'image: mongo:latest'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'image: versity/versitygw:latest'
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'replace_compose_tag "\$service_name" "\$LATEST_VERSION"'
  assert_file_contains "$ROOT_DIR/update_containers.sh" 'replace_compose_tag "\$service_name" "\$LATEST_SAME_MAJOR"'
}

test_infrastructure_latest_tags_can_be_pinned() {
  local ws
  ws="$(make_workspace)"

  (
    cd "$ws" || exit 1
    source ./shared_functions.sh

    replace_compose_tag nginx 1.31.6
    replace_compose_tag cloudflared 2026.9.1
    replace_compose_tag mongo 7.0.43
    replace_compose_tag versitygw v1.8.0

    grep -Eq '^[[:space:]]*image: nginx:1\.31\.6$' "$COMPOSE_FILE" || exit 1
    grep -Eq '^[[:space:]]*image: cloudflare/cloudflared:2026\.9\.1$' "$COMPOSE_FILE" || exit 1
    grep -Eq '^[[:space:]]*image: mongo:7\.0\.43$' "$COMPOSE_FILE" || exit 1
    grep -Eq '^[[:space:]]*image: versity/versitygw:v1\.8\.0$' "$COMPOSE_FILE" || exit 1
    ! grep -Eq '^[[:space:]]*image: (nginx|cloudflare/cloudflared|mongo|versity/versitygw):latest$' "$COMPOSE_FILE"
  )
}

test_ci_has_pinned_static_validation() {
  assert_file_contains "$ROOT_DIR/.github/workflows/shell-tests.yml" 'shellcheck --severity=error'
  assert_file_contains "$ROOT_DIR/.github/workflows/shell-tests.yml" 'actionlint@v1\.7\.12'
  assert_file_contains "$ROOT_DIR/.github/workflows/shell-tests.yml" 'GOPATH.*actionlint'
  assert_file_contains "$ROOT_DIR/.github/workflows/shell-tests.yml" 'docker compose.*config -q'
  if grep -RE 'uses: [^ ]+@v[0-9]' "$ROOT_DIR/.github/workflows" "$ROOT_DIR/image-builder/.github/workflows"; then
    return 1
  fi
  assert_file_contains "$ROOT_DIR/requirements-docs.txt" '^mkdocs-material==[0-9]'
  assert_file_contains "$ROOT_DIR/requirements-docs.txt" '^mkdocs-glightbox==[0-9]'
  assert_file_contains "$ROOT_DIR/requirements-docs.txt" '^mkdocs-git-revision-date-localized-plugin==[0-9]'
  assert_file_contains "$ROOT_DIR/requirements-docs.txt" '^mike==[0-9]'
  assert_file_contains "$ROOT_DIR/mkdocs.yml" '^site_url: https://ne0n09\.github\.io/cloudflared-remotefalcon/$'
  assert_file_contains "$ROOT_DIR/mkdocs.yml" '^[[:space:]]+provider: mike$'
  assert_file_not_contains "$ROOT_DIR/mkdocs.yml" 'install/github\.md'
  [[ ! -e "$ROOT_DIR/docs/install/github.md" ]] || return 1
  assert_file_contains "$ROOT_DIR/.github/workflows/ci.yml" 'mkdocs build --strict'
  assert_file_contains "$ROOT_DIR/.github/workflows/ci.yml" 'fetch-depth: 0'
  assert_file_not_contains "$ROOT_DIR/.github/workflows/ci.yml" 'mkdocs gh-deploy'
  if grep -RE 'ubuntu-latest|actions/checkout@11d5960a326750d5838078e36cf38b85af677262|actions/setup-python@a26af69be951a213d495a4c3e4e4022e16d87065|actions/cache@0057852bfaa89a56745cba8c7296529d2fc39830' "$ROOT_DIR/.github/workflows"; then
    return 1
  fi
  assert_file_contains "$ROOT_DIR/.github/workflows/ci.yml" 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7\.0\.1'
  assert_file_contains "$ROOT_DIR/.github/workflows/ci.yml" 'actions/setup-python@5fda3b95a4ea91299a34e894583c3862153e4b97 # v7\.0\.0'
  assert_file_contains "$ROOT_DIR/.github/workflows/ci.yml" 'actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6\.1\.0'
  assert_file_contains "$ROOT_DIR/.github/workflows/release.yml" 'mike deploy --push --update-aliases'
  assert_file_contains "$ROOT_DIR/.github/workflows/release.yml" 'mike set-default --push latest'
  assert_file_contains "$ROOT_DIR/.github/workflows/docs-historical.yml" 'default: v2026\.9\.27\.6'
  assert_file_contains "$ROOT_DIR/.github/workflows/docs-historical.yml" 'default: legacy-private-builder'
}

test_public_backend_workflow_is_multiarch_and_coordinated() {
  local workflow="$ROOT_DIR/.github/workflows/build-public-images.yml"

  assert_file_contains "$workflow" '^  packages: write$'
  assert_file_contains "$workflow" '^          context: \.$'
  assert_file_contains "$workflow" '^    runs-on: \$\{\{ matrix\.runner \}\}$'
  assert_file_contains "$workflow" '^            runner: ubuntu-24\.04$'
  assert_file_contains "$workflow" '^            runner: ubuntu-24\.04-arm$'
  assert_file_not_contains "$workflow" 'ubuntu-latest'
  assert_file_contains "$workflow" '^          platforms: \$\{\{ matrix\.platform \}\}$'
  assert_file_contains "$workflow" 'short_sha \}\}-\$\{\{ matrix\.architecture'
  assert_file_contains "$workflow" 'index\("amd64"\) != null'
  assert_file_contains "$workflow" 'index\("arm64"\) != null'
  assert_file_contains "$workflow" '^      - name: Smoke test native architecture image$'
  assert_file_contains "$workflow" 'mongo:7\.0\.43'
  assert_file_contains "$workflow" 'docker exec --user mongodb --env HOME=/tmp "\$mongo_container" mongosh --quiet'
  assert_file_contains "$workflow" "docker image inspect --format '\{\{\.Architecture\}\}'"
  assert_file_contains "$workflow" "docker inspect --format '\{\{\.State\.Running\}\}'"
  assert_file_contains "$workflow" 'remained running on \$ARCHITECTURE with MongoDB available'
  assert_file_contains "$workflow" 'file: apps/\$\{\{ matrix\.service \}\}/Dockerfile'
  assert_file_contains "$workflow" '^  promote:$'
  assert_file_contains "$workflow" '^      - build$'
  assert_file_contains "$workflow" 'docker manifest inspect'
  assert_file_contains "$workflow" "if: github.event_name == 'workflow_dispatch' \|\| steps.check.outputs.exists == 'false'"
  assert_file_contains "$workflow" "if: github.event_name == 'workflow_dispatch' \|\| needs.prepare.outputs.release_exists == 'false'"
  assert_file_contains "$workflow" 'docker buildx imagetools create'
  assert_file_contains "$workflow" '--tag "\$\{IMAGE\}:\$\{SHA_TAG\}"'
  assert_file_not_contains "$workflow" 'apps/ui'
  assert_file_not_contains "$workflow" 'build-args:'
  assert_file_contains "$workflow" '^  contract:$'
  assert_file_contains "$workflow" '^    needs: contract$'
  assert_file_contains "$workflow" 'check_upstream_build_args\.py'
  [[ $(grep -Ec '^          - (plugins-api|control-panel|viewer|external-api)$' "$workflow") == 8 ]] || return 1
}

test_upstream_arg_monitor_detects_contract_drift() {
  local fixture="$TEST_TMP/arg-monitor"
  local checker="$ROOT_DIR/.github/scripts/check_upstream_build_args.py"
  local monitor="$ROOT_DIR/.github/workflows/monitor-upstream-build-args.yml"
  mkdir -p "$fixture/upstream/apps/example"

  python3 - "$ROOT_DIR/.github/upstream-build-args.json" <<'PY' || return 1
import json
import sys

with open(sys.argv[1], encoding="utf-8") as baseline_file:
    baseline = json.load(baseline_file)

assert baseline["approved_upstream_commit"] == "a34d0f5f0ea62ab6585bbc0767b71b87783350c0"
ui = baseline["services"]["ui"]
assert "SELF_HOSTED" in ui["provided_args"]
assert "SELF_HOSTED" in ui["args"] and ui["args"]["SELF_HOSTED"] is None
PY

  git -C "$fixture/upstream" init -q
  git -C "$fixture/upstream" config user.name test
  git -C "$fixture/upstream" config user.email test@example.com
  printf 'FROM scratch\nARG EXISTING=ok\n' > "$fixture/upstream/apps/example/Dockerfile"
  git -C "$fixture/upstream" add apps/example/Dockerfile
  git -C "$fixture/upstream" commit -qm baseline
  cat > "$fixture/baseline.json" <<'JSON'
{
  "services": {
    "example": {
      "dockerfile": "apps/example/Dockerfile",
      "provided_args": [],
      "args": {"EXISTING": "ok"}
    }
  }
}
JSON

  python3 "$checker" --baseline "$fixture/baseline.json" \
    --upstream-root "$fixture/upstream" --report "$fixture/ok.md" || return 1
  assert_file_contains "$fixture/ok.md" 'No Dockerfile `ARG` drift was detected'

  printf 'ARG REQUIRED_VALUE\n' >> "$fixture/upstream/apps/example/Dockerfile"
  if python3 "$checker" --baseline "$fixture/baseline.json" \
    --upstream-root "$fixture/upstream" --report "$fixture/drift.md"; then
    return 1
  fi
  assert_file_contains "$fixture/drift.md" 'added `REQUIRED_VALUE`'
  assert_file_contains "$fixture/drift.md" 'HIGH RISK: no default and not supplied'
  assert_file_contains "$monitor" '^  issues: write$'
  assert_file_contains "$monitor" 'gh issue create'
  assert_file_contains "$monitor" '--assignee "\$GITHUB_REPOSITORY_OWNER"'
  assert_file_contains "$monitor" 'gh issue close'
}

test_fresh_deployment_harness_safety() {
  bash -n "$ROOT_DIR/tests/fresh-deployment-test.sh" || return 1
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" 'Rerun with --replace-running on a dedicated test host'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" 'Refusing unsafe cleanup path'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" './configure-rf.sh -y --docker-mode manual'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" 'update_scripts.sh --version "\$VERSION"'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" 'ghcr.io/\$\{public_repo\}/\$\{service\}'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" 'UI was not built locally'
  assert_file_contains "$ROOT_DIR/tests/fresh-deployment-test.sh" 'remove_local_app_images'
}

test_release_archive_excludes_documentation() {
  assert_file_contains "$ROOT_DIR/.github/workflows/release.yml" 'install-manifest\.txt'
  assert_file_contains "$ROOT_DIR/.github/workflows/release.yml" 'release_paths'
  assert_file_not_contains "$ROOT_DIR/install-manifest.txt" '(^|[[:space:]])docs(/|[[:space:]])'
}

test_github_release_uses_documented_notes() {
  local output missing_version
  output="$TEST_TMP/github-release-notes.md"
  missing_version="$TEST_TMP/missing-version"

  bash "$ROOT_DIR/tests/extract-release-notes.sh" \
    "$ROOT_DIR/VERSION" "$ROOT_DIR/docs/release-notes.md" "$output" || return 1
  assert_file_contains "$output" "^## $(cat "$ROOT_DIR/VERSION")$" || return 1
  assert_file_contains "$output" '^-[[:space:]]+[^[:space:]]' || return 1
  assert_file_contains "$output" "^\[Full documentation\]\(https://ne0n09.github.io/cloudflared-remotefalcon/$(cat "$ROOT_DIR/VERSION")/release-notes/\)$" || return 1
  assert_file_not_contains "$output" '^## 2026\.10\.5$' || return 1

  printf '1900.1.1\n' > "$missing_version"
  if bash "$ROOT_DIR/tests/extract-release-notes.sh" \
    "$missing_version" "$ROOT_DIR/docs/release-notes.md" "$TEST_TMP/missing-notes.md" >/dev/null 2>&1; then
    return 1
  fi

  assert_file_contains "$ROOT_DIR/.github/workflows/release.yml" 'body_path: github-release-notes\.md' || return 1
  assert_file_not_contains "$ROOT_DIR/.github/workflows/release.yml" 'generate_release_notes: true'
}

test_install_manifest_is_authoritative() {
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^executable configure-rf\.sh$' || return 1
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^executable mongo_init\.sh$' || return 1
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^executable upgrade_installation\.sh$' || return 1
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^template remotefalcon/compose\.yaml$' || return 1
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^release-dir tests$' || return 1
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^retired minio_init\.sh$' || return 1
  assert_file_contains "$ROOT_DIR/install-manifest.txt" '^retired revert\.sh$' || return 1
  assert_file_contains "$ROOT_DIR/update_scripts.sh" 'mapfile -t scripts.*"\$manifest"' || return 1
  assert_file_not_contains "$ROOT_DIR/update_scripts.sh" '^scripts=\('
}

test_upgrade_installer_discovers_installation() {
  local ws home_dir install_root run_dir installer
  ws="$(mktemp -d "$TEST_TMP/installer-discovery.XXXXXX")"
  home_dir="$ws/home"
  install_root="$home_dir/cloudflared-remotefalcon"
  run_dir="$ws/unrelated"
  installer="$ws/install.sh"
  mkdir -p "$install_root/remotefalcon" "$run_dir"
  touch "$install_root/configure-rf.sh" \
    "$install_root/shared_functions.sh" \
    "$install_root/update_containers.sh" \
    "$install_root/remotefalcon/compose.yaml" \
    "$install_root/remotefalcon/.env"
  cp "$ROOT_DIR/install.sh" "$installer"
  sed -i '/^resolve_update_target$/a printf '\''%s\\n%s\\n'\'' "$TARGET_DIR" "$PWD" > "$MOCK_DISCOVERY_LOG"; exit 0' "$installer"

  (
    cd "$run_dir" || exit 1
    HOME="$home_dir" MOCK_DISCOVERY_LOG="$ws/discovery.log" \
      bash "$installer" --update --no-configure
  ) || return 1

  [[ "$(sed -n '1p' "$ws/discovery.log")" == "$install_root" ]] || return 1
  [[ "$(sed -n '2p' "$ws/discovery.log")" == "$install_root" ]] || return 1
}

test_installer_stops_when_release_update_fails() {
  local ws target payload bin archive checksum status
  ws="$(mktemp -d "$TEST_TMP/installer-update-failure.XXXXXX")"
  target="$ws/target"
  payload="$ws/payload"
  bin="$ws/bin"
  archive="$ws/cloudflared-remotefalcon.tar.gz"
  checksum="$ws/SHA256SUMS"
  mkdir -p "$target/remotefalcon" "$payload" "$bin"

  touch "$target/configure-rf.sh" \
    "$target/shared_functions.sh" \
    "$target/update_containers.sh" \
    "$target/remotefalcon/compose.yaml" \
    "$target/remotefalcon/.env"
  cat > "$target/upgrade_installation.sh" <<'MOCK'
#!/usr/bin/env bash
printf 'old upgrader ran\n' > "$MOCK_OLD_UPGRADER_MARKER"
MOCK
  chmod +x "$target/upgrade_installation.sh"

  cat > "$payload/update_scripts.sh" <<'MOCK'
#!/usr/bin/env bash
echo 'mock release validation failed' >&2
exit 42
MOCK
  chmod +x "$payload/update_scripts.sh"
  tar -czf "$archive" -C "$payload" .
  printf '%s  cloudflared-remotefalcon.tar.gz\n' \
    "$(sha256sum "$archive" | awk '{print $1}')" > "$checksum"

  cat > "$bin/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == info || "$*" == 'compose version' ]]; then
  exit 0
fi
exit 1
MOCK
  cat > "$bin/curl" <<'MOCK'
#!/usr/bin/env bash
output=''
url=''
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) output="$2"; shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  */cloudflared-remotefalcon.tar.gz) cp "$MOCK_RELEASE_ARCHIVE" "$output" ;;
  */SHA256SUMS) cp "$MOCK_RELEASE_CHECKSUM" "$output" ;;
  *) exit 1 ;;
esac
MOCK
  chmod +x "$bin/docker" "$bin/curl"

  status=0
  PATH="$bin:$PATH" \
    MOCK_RELEASE_ARCHIVE="$archive" \
    MOCK_RELEASE_CHECKSUM="$checksum" \
    MOCK_OLD_UPGRADER_MARKER="$ws/old-upgrader-ran" \
    bash "$ROOT_DIR/install.sh" --update --target "$target" > "$ws/install.out" 2>&1 || status=$?
  if [[ "$status" -ne 42 ]]; then
    echo "Expected installer status 42 from the failed updater; got $status"
    return 1
  fi

  [[ ! -e "$ws/old-upgrader-ran" ]] || {
    echo 'The existing upgrader ran after the release updater failed'
    return 1
  }
  assert_file_contains "$ws/install.out" 'mock release validation failed'
}

test_upgrade_installs_required_jq() {
  local ws bin upgrade
  ws="$(mktemp -d "$TEST_TMP/upgrade-jq.XXXXXX")"
  bin="$ws/bin"
  upgrade="$ws/upgrade_installation.sh"
  mkdir -p "$bin"
  cp "$ROOT_DIR/upgrade_installation.sh" "$upgrade"
  sed -i '/^ensure_jq_installed$/a exit 0' "$upgrade"
  ln -s "$(command -v dirname)" "$bin/dirname"

  cat > "$bin/sudo" <<'MOCK'
#!/bin/bash
exec "$@"
MOCK
  cat > "$bin/apt-get" <<'MOCK'
#!/bin/bash
if [[ "$1" == update ]]; then
  exit 0
fi
if [[ "$1" == install && "$*" == *" jq"* ]]; then
  printf '#!/bin/bash\nexit 0\n' > "$MOCK_JQ_BIN/jq"
  /bin/chmod +x "$MOCK_JQ_BIN/jq"
  exit 0
fi
exit 1
MOCK
  chmod +x "$bin/sudo" "$bin/apt-get"

  PATH="$bin" MOCK_JQ_BIN="$bin" /bin/bash "$upgrade" > "$ws/success.out" || return 1
  [[ -x "$bin/jq" ]] || return 1
  assert_file_contains "$ws/success.out" '^jq installation complete\.$' || return 1

  rm -f "$bin/jq"
  printf '#!/bin/bash\nexit 1\n' > "$bin/apt-get"
  chmod +x "$bin/apt-get"
  if PATH="$bin" MOCK_JQ_BIN="$bin" /bin/bash "$upgrade" > "$ws/failure.out" 2>&1; then
    return 1
  fi
  assert_file_contains "$ws/failure.out" '^jq installation failed\. Install jq and rerun the upgrade\.$'
}

test_legacy_upgrade_is_orchestrated() {
  local ws expected
  ws="$(mktemp -d "$TEST_TMP/legacy-upgrade.XXXXXX")"
  cp "$ROOT_DIR/upgrade_installation.sh" "$ws/"

  cat > "$ws/shared_functions.sh" <<'MOCK'
#!/usr/bin/env bash
CYAN=
GREEN=
NC=
check_compose_exists() { :; }
check_env_exists() { :; }
parse_env() { :; }
mongo_init() { printf 'mongo-init\n' >> "$MOCK_UPGRADE_LOG"; }
github_workflow_builds_configured() { return 1; }
rf_compose() {
  printf 'compose %s\n' "$*" >> "$MOCK_UPGRADE_LOG"
  if [[ "$*" == "ps --services --filter status=running" ]]; then
    printf 'nginx\n'
  fi
}
MOCK
  cat > "$ws/update_containers.sh" <<'MOCK'
#!/usr/bin/env bash
printf 'update %s\n' "$*" >> "$MOCK_UPGRADE_LOG"
MOCK
  cat > "$ws/versitygw_init.sh" <<'MOCK'
#!/usr/bin/env bash
printf 'migrate\n' >> "$MOCK_UPGRADE_LOG"
MOCK
  cat > "$ws/health_check.sh" <<'MOCK'
#!/usr/bin/env bash
printf 'health %s\n' "$*" >> "$MOCK_UPGRADE_LOG"
MOCK
  printf '#!/usr/bin/env bash\nexit 0\n' > "$ws/jq"
  chmod +x "$ws"/*.sh
  export MOCK_UPGRADE_LOG="$ws/upgrade.log"

  PATH="$ws:$PATH" RF_DOCKER_GROUP_ADDED=true "$ws/upgrade_installation.sh" > "$ws/upgrade.out" || return 1

  expected="$ws/expected.log"
  cat > "$expected" <<'EXPECTED'
compose config -q
mongo-init
compose up -d versitygw
compose ps --services --filter status=running
compose restart nginx
update all auto-apply
migrate
compose up -d --remove-orphans
health 0s
EXPECTED
  cmp "$expected" "$MOCK_UPGRADE_LOG" || return 1
  assert_file_contains "$ws/upgrade.out" "Run 'newgrp docker' now"
  assert_file_contains "$ROOT_DIR/install.sh" 'exec "\$TARGET_DIR/upgrade_installation\.sh"'
  assert_file_contains "$ROOT_DIR/update_scripts.sh" '--no-configure'
}

test_legacy_upgrade_rebuilds_platform_images_as_one_workflow() {
  local ws
  ws="$(mktemp -d "$TEST_TMP/legacy-platform-rebuild.XXXXXX")"
  cp "$ROOT_DIR/upgrade_installation.sh" "$ws/"
  touch "$ws/.rf-platform-rebuild-required"

  cat > "$ws/shared_functions.sh" <<'MOCK'
#!/usr/bin/env bash
CYAN=
GREEN=
RED=
NC=
REPO=test-owner/test-repo
GITHUB_PAT=ghp_test
check_compose_exists() { :; }
check_env_exists() { :; }
parse_env() { :; }
mongo_init() { :; }
rf_compose() {
  if [[ "$*" == "ps --services --filter status=running" ]]; then printf 'nginx\n'; fi
}
MOCK
  cat > "$ws/run_workflow.sh" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$MOCK_BATCH_WORKFLOW_LOG"
MOCK
  for script in jq update_containers.sh versitygw_init.sh health_check.sh; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$ws/$script"
  done
  chmod +x "$ws"/*.sh
  export MOCK_BATCH_WORKFLOW_LOG="$ws/batch-workflow.log"

  PATH="$ws:$PATH" RF_PLATFORM_SHA_OVERRIDE=1234567890abcdef1234567890abcdef12345678 \
    "$ws/upgrade_installation.sh" >/dev/null || return 1

  assert_file_contains "$ws/batch-workflow.log" '^plugins-api=1234567890abcdef1234567890abcdef12345678 control-panel=1234567890abcdef1234567890abcdef12345678 viewer=1234567890abcdef1234567890abcdef12345678 ui=1234567890abcdef1234567890abcdef12345678 external-api=1234567890abcdef1234567890abcdef12345678$'
  [[ ! -e "$ws/.rf-platform-rebuild-required" ]] || return 1
}

test_legacy_upgrade_can_migrate_to_public_images() {
  local ws
  ws="$(mktemp -d "$TEST_TMP/legacy-public-migration.XXXXXX")"
  mkdir -p "$ws/remotefalcon"
  cp "$ROOT_DIR/upgrade_installation.sh" "$ws/"
  cat > "$ws/remotefalcon/.env" <<'ENV'
REPO=test-owner/test-repo
GITHUB_PAT=ghp_test
RF_IMAGE_TAG_MODE=app
DOCKERFILE=Dockerfile
ENV
  cat > "$ws/remotefalcon/compose.yaml" <<'COMPOSE'
services:
  plugins-api:
    image: ghcr.io/${REPO}/plugins-api:old
  control-panel:
    image: ghcr.io/${REPO}/control-panel:old
  viewer:
    image: ghcr.io/${REPO}/viewer:old
  ui:
    image: ghcr.io/${REPO}/ui:old
  external-api:
    image: ghcr.io/${REPO}/external-api:old
COMPOSE

  cat > "$ws/shared_functions.sh" <<'MOCK'
#!/usr/bin/env bash
CYAN= GREEN= RED= YELLOW= BLUE= NC=
ENV_FILE="$SCRIPT_DIR/remotefalcon/.env"
COMPOSE_FILE="$SCRIPT_DIR/remotefalcon/compose.yaml"
check_compose_exists() { :; }
check_env_exists() { :; }
parse_env() { set -a; source "$ENV_FILE"; set +a; }
mongo_init() { :; }
public_backend_images_supported() { return 0; }
github_workflow_builds_configured() { [[ "$REPO" != username/repo && -n "$GITHUB_PAT" ]]; }
validate_github_user() { :; }
validate_github_repo() { :; }
check_ui_build_memory() {
  if [[ "${MOCK_LOW_UI_MEMORY:-false}" == true ]]; then
    printf 'low-memory\n' >> "$MOCK_PUBLIC_MIGRATION_LOG"
    return 1
  fi
}
replace_compose_tag() { printf 'tag %s %s\n' "$1" "$2" >> "$MOCK_PUBLIC_MIGRATION_LOG"; }
update_compose_image_path() { printf 'public-paths\n' >> "$MOCK_PUBLIC_MIGRATION_LOG"; }
rf_compose() {
  printf 'compose %s\n' "$*" >> "$MOCK_PUBLIC_MIGRATION_LOG"
  if [[ "${MOCK_PUBLIC_MIGRATION_INTERRUPT:-false}" == true && "$*" == "build ui" ]]; then kill -INT "$$"; return 130; fi
  if [[ "${MOCK_PUBLIC_MIGRATION_FAIL:-false}" == true && "$*" == "pull plugins-api control-panel viewer external-api" ]]; then return 1; fi
  if [[ "$*" == "ps --services --filter status=running" ]]; then printf 'nginx\n'; fi
}
MOCK
  cat > "$ws/gh" <<'MOCK'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$MOCK_PUBLIC_MIGRATION_LOG"
if [[ "$*" == "api --paginate repos/test-owner/test-repo/actions/workflows --jq "* ]]; then
  printf '.github/workflows/build.yml\tactive\n'
fi
MOCK
  cat > "$ws/run_workflow.sh" <<'MOCK'
#!/usr/bin/env bash
printf 'private-workflow %s\n' "$*" >> "$MOCK_PUBLIC_MIGRATION_LOG"
MOCK
  for script in jq docker update_containers.sh versitygw_init.sh health_check.sh; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$ws/$script"
  done
  chmod +x "$ws"/*.sh "$ws/gh" "$ws/jq" "$ws/docker"
  export MOCK_PUBLIC_MIGRATION_LOG="$ws/migration.log"

  if PATH="$ws:$PATH" RF_MIGRATE_PUBLIC_IMAGES=true MOCK_LOW_UI_MEMORY=true \
      RF_PLATFORM_SHA_OVERRIDE=1234567890abcdef1234567890abcdef12345678 \
      "$ws/upgrade_installation.sh" > "$ws/low-memory.out" 2>&1; then
    return 1
  fi
  assert_file_contains "$ws/migration.log" '^low-memory$' || return 1
  assert_file_not_contains "$ws/migration.log" '^gh |compose pull|compose build|compose up' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^REPO=test-owner/test-repo$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^GITHUB_PAT=ghp_test$' || return 1
  : > "$ws/migration.log"

  PATH="$ws:$PATH" RF_MIGRATE_PUBLIC_IMAGES=true \
    RF_PLATFORM_SHA_OVERRIDE=1234567890abcdef1234567890abcdef12345678 \
    "$ws/upgrade_installation.sh" > "$ws/migration.out" || return 1

  assert_file_contains "$ws/remotefalcon/.env" '^REPO=username/repo$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^GITHUB_PAT=$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^RF_IMAGE_TAG_MODE=platform$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^DOCKERFILE=Dockerfile.dev$' || return 1
  assert_file_contains "$ws/migration.log" 'gh api --method PUT repos/test-owner/test-repo/actions/workflows/build.yml/disable' || return 1
  assert_file_contains "$ws/migration.log" 'compose pull plugins-api control-panel viewer external-api' || return 1
  assert_file_contains "$ws/migration.log" 'compose build ui' || return 1
  assert_file_not_contains "$ws/migration.log" 'private-workflow|/enable' || return 1
  assert_file_contains "$ws/migration.out" 'Migrated to public backend images' || return 1
  [[ ! -e "$ws/.rf-platform-rebuild-required" ]] || return 1

  cat > "$ws/remotefalcon/.env" <<'ENV'
REPO=test-owner/test-repo
GITHUB_PAT=ghp_test
RF_IMAGE_TAG_MODE=app
DOCKERFILE=Dockerfile
ENV
  touch "$ws/.rf-platform-rebuild-required"
  : > "$ws/migration.log"
  if PATH="$ws:$PATH" RF_MIGRATE_PUBLIC_IMAGES=true MOCK_PUBLIC_MIGRATION_FAIL=true \
      RF_PLATFORM_SHA_OVERRIDE=1234567890abcdef1234567890abcdef12345678 \
      "$ws/upgrade_installation.sh" > "$ws/migration-failure.out" 2>&1; then
    return 1
  fi
  assert_file_contains "$ws/remotefalcon/.env" '^REPO=test-owner/test-repo$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^GITHUB_PAT=ghp_test$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^RF_IMAGE_TAG_MODE=app$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^DOCKERFILE=Dockerfile$' || return 1
  assert_file_contains "$ws/migration.log" 'gh api --method PUT repos/test-owner/test-repo/actions/workflows/build.yml/enable' || return 1
  assert_file_contains "$ws/migration-failure.out" 'Restoring the private-builder configuration' || return 1
  assert_file_not_contains "$ws/migration.log" 'compose up|ghcr.io/username/repo' || return 1
  [[ -e "$ws/.rf-platform-rebuild-required" ]] || return 1

  : > "$ws/migration.log"
  if PATH="$ws:$PATH" RF_MIGRATE_PUBLIC_IMAGES=true MOCK_PUBLIC_MIGRATION_INTERRUPT=true \
      RF_PLATFORM_SHA_OVERRIDE=1234567890abcdef1234567890abcdef12345678 \
      "$ws/upgrade_installation.sh" > "$ws/migration-interrupt.out" 2>&1; then
    return 1
  fi
  assert_file_contains "$ws/remotefalcon/.env" '^REPO=test-owner/test-repo$' || return 1
  assert_file_contains "$ws/remotefalcon/.env" '^GITHUB_PAT=ghp_test$' || return 1
  assert_file_contains "$ws/migration.log" 'gh api --method PUT repos/test-owner/test-repo/actions/workflows/build.yml/enable' || return 1
  assert_file_not_contains "$ws/migration.log" 'compose up|ghcr.io/username/repo' || return 1
  assert_file_contains "$ws/migration-interrupt.out" 'Migration interrupted.*Restoring the private-builder configuration'
}

test_upgrade_handles_missing_docker_group_access() {
  local ws bin installer current_user
  command -v script >/dev/null 2>&1 || {
    echo "The script command is required for the interactive installer test."
    return 1
  }
  ws="$(mktemp -d "$TEST_TMP/docker-access.XXXXXX")"
  bin="$ws/bin"
  installer="$ws/install.sh"
  current_user="$(id -un)"
  mkdir -p "$bin" "$ws/target/remotefalcon"
  touch "$ws/target/configure-rf.sh" \
    "$ws/target/shared_functions.sh" \
    "$ws/target/update_containers.sh" \
    "$ws/target/remotefalcon/compose.yaml" \
    "$ws/target/remotefalcon/.env"
  cp "$ROOT_DIR/install.sh" "$installer"
  # Stop immediately after the access preflight so this test never downloads or
  # modifies an installation. The re-executed installer must reach this point.
  sed -i '/^ensure_update_docker_access$/a exit 0' "$installer"

  cat > "$bin/docker" <<'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "info" && "${MOCK_DOCKER_ACCESS:-false}" == "true" ]]; then
  exit 0
fi
if [[ "$1" == "compose" && "$2" == "version" && "${MOCK_DOCKER_ACCESS:-false}" == "true" ]]; then
  exit 0
fi
exit 1
MOCK
  cat > "$bin/sudo" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  -v)
    exit 0
    ;;
  docker)
    MOCK_DOCKER_ACCESS=true docker "${@:2}"
    ;;
  groupadd|usermod)
    printf '%s\n' "$*" >> "$MOCK_DOCKER_GROUP_LOG"
    ;;
  -u)
    shift 4
    export MOCK_DOCKER_ACCESS=true
    exec "$@"
    ;;
  *)
    exit 1
    ;;
esac
MOCK
  chmod +x "$bin/docker" "$bin/sudo"

  export MOCK_DOCKER_GROUP_LOG="$ws/group.log"
  PATH="$bin:$PATH" printf 'y\n' | PATH="$bin:$PATH" script -qec \
    "bash '$installer' --update --target '$ws/target' --version test --no-configure" \
    /dev/null > "$ws/output.log" || return 1

  assert_file_contains "$ws/output.log" "Add '$current_user' to the docker group and continue the upgrade\?"
  assert_file_contains "$ws/output.log" 'Docker access configured\. Continuing the upgrade now'
  assert_file_contains "$ws/output.log" "run 'newgrp docker' in this SSH session"
  assert_file_contains "$ws/group.log" '^groupadd --force docker$'
  assert_file_contains "$ws/group.log" "^usermod -aG docker $current_user$"
  if [[ "${RF_RELEASE_PAYLOAD_TESTS:-false}" != true ]]; then
    assert_file_contains "$ROOT_DIR/docs/updates.md" 'asks whether to add that user to the `docker` group before changing any installation files'
  fi
}

test_fresh_public_install_uses_hybrid_images() {
  assert_file_contains "$ROOT_DIR/configure-rf.sh" '\[ "\$pending_changes" = false \] && \[ "\$pending_arg_changes" = false \]'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'Public AMD64/ARM64 backend images will be pulled anonymously'
  assert_file_contains "$ROOT_DIR/configure-rf.sh" 'rf_compose build ui'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'image: ghcr.io/\$\{RF_BACKEND_IMAGE_REPO:-ne0n09/cloudflared-remotefalcon\}/plugins-api:latest'
  assert_file_contains "$ROOT_DIR/remotefalcon/compose.yaml" 'image: ui:latest'
}

test_posthog_relay_uses_assets_ingest_and_visitor_ip() {
  local nginx="$ROOT_DIR/remotefalcon/default.conf"
  local compose="$ROOT_DIR/remotefalcon/compose.yaml"

  assert_file_contains "$compose" 'context: https://github.com/Remote-Falcon/remote-falcon-platform\.git#main:apps/ui'
  assert_file_contains "$compose" 'YOUR_POSTHOG_HOST=\$\{PUBLIC_POSTHOG_HOST:-https://us\.i\.posthog\.com\}'
  assert_file_contains "$nginx" 'location \^~ /rf-relay/static/'
  assert_file_contains "$nginx" 'location \^~ /rf-relay/array/'
  assert_file_contains "$nginx" 'location \^~ /rf-relay/'
  assert_file_contains "$nginx" '"https://eu\.i\.posthog\.com" eu-assets\.i\.posthog\.com;'
  assert_file_contains "$nginx" 'default[[:space:]]+us\.i\.posthog\.com;'
  assert_file_contains "$nginx" 'proxy_set_header X-Forwarded-For \$http_cf_connecting_ip;'
  assert_file_contains "$nginx" 'proxy_set_header Authorization \$posthog_authorization;'
  assert_file_contains "$nginx" 'proxy_ssl_verify on;'
  assert_file_contains "$nginx" 'client_max_body_size 64m;'
  assert_file_contains "$ROOT_DIR/shared_functions.sh" '^prepare_posthog_ui_source\(\)'
  assert_file_contains "$ROOT_DIR/shared_functions.sh" "api_host: '/rf-relay'"
}

test_posthog_ui_source_context_is_managed_only_when_enabled() {
  local ws source_file
  ws="$(make_workspace)"
  source_file="$ws/remotefalcon/.posthog-ui-source/main/apps/ui/src/utils/analytics/posthogOptions.js"
  mkdir -p "$(dirname "$source_file")"
  printf '%s\n' main > "$ws/remotefalcon/.posthog-ui-source/main/.platform-ref"
  printf "export const options = { api_host: '/rf-relay' };\n" > "$source_file"

  (
    # shellcheck source=/dev/null
    source "$ws/shared_functions.sh"
    parse_env "$ws/remotefalcon/.env"
    PUBLIC_POSTHOG_KEY=phc_test
    PUBLIC_POSTHOG_HOST=https://us.i.posthog.com
    posthog_ui_source_transition_needed || exit 1
    prepare_posthog_ui_source
    grep -Fq 'context: ./.posthog-ui-source/main/apps/ui' "$COMPOSE_FILE"
    posthog_ui_source_transition_needed && exit 1

    PUBLIC_POSTHOG_KEY=''
    posthog_ui_source_transition_needed || exit 1
    prepare_posthog_ui_source
    grep -Fq 'remote-falcon-platform.git#main:apps/ui' "$COMPOSE_FILE"
    posthog_ui_source_transition_needed && exit 1

    PUBLIC_POSTHOG_KEY=phc_test
    PUBLIC_POSTHOG_HOST=''
    validate_posthog_relay_config && exit 1
    PUBLIC_POSTHOG_HOST=https://unsupported.example.com
    validate_posthog_relay_config && exit 1
    PUBLIC_POSTHOG_HOST=https://eu.i.posthog.com
    validate_posthog_relay_config
  )
}

test_remote_deploy_checks_built_services_before_full_stack() {
  assert_file_contains "$ROOT_DIR/run_workflow.sh" 'wait_for_deployed_services "\$\{services\[@\]\}"'
  assert_file_not_contains "$ROOT_DIR/run_workflow.sh" '"\$HEALTH_CHECK_SCRIPT" 0s'
  assert_file_contains "$ROOT_DIR/run_workflow.sh" 'up -d --force-recreate "\$\{services\[@\]\}"'
}

test_release_updater_merges_live_config() {
  local ws target mode="${1:-update}"
  ws="$(make_workspace)"
  with_mocks "$ws"
  target="$(mktemp -d "$TEST_TMP/update-target.XXXXXX")"
  mkdir -p "$target/remotefalcon"
  cat > "$target/remotefalcon/.env" <<'ENV'
DOMAIN=existing.example.com
PUBLIC_POSTHOG_KEY=phc_test
PUBLIC_POSTHOG_HOST=https://eu.i.posthog.com
MONGO_INITDB_ROOT_USERNAME=existing-user
MONGO_INITDB_ROOT_PASSWORD=existing-password
MONGO_URI=mongodb://${MONGO_APP_USERNAME}:${MONGO_APP_PASSWORD}@mongo:27017/remote-falcon?authSource=remote-falcon
CUSTOM_SETTING=preserved
MONGO_APP_USERNAME=existing-app
MONGO_APP_PASSWORD=existing-app-password
ENV
  printf 'VERSITYGW_PATH=/home/versitygw-volume   \n' >> "$target/remotefalcon/.env"
  cat > "$target/remotefalcon/compose.yaml" <<'COMPOSE'
services:
  mongo:
    image: mongo:4.4.29
  plugins-api:
    image: ghcr.io/example/plugins-api:abc1234
  nginx:
    image: nginx:1.31.10
  ui:
    build:
      context: https://github.com/Remote-Falcon/remote-falcon-platform.git#057e44426462af5e20d82fd0a987cfe0902d0dcf:apps/ui
    image: ui:057e444
COMPOSE
  printf 'old nginx configuration\n' > "$target/remotefalcon/default.conf"
  printf 'old\n' > "$target/VERSION"
  printf '#!/bin/bash\n' > "$target/minio_init.sh"
  printf '#!/bin/bash\n' > "$target/revert.sh"

  RF_SKIP_UPDATE_TESTS=true bash "$ROOT_DIR/update_scripts.sh" \
    --install-from "$ROOT_DIR" --target "$target" --mode "$mode" || return 1

  [[ "$(cat "$target/VERSION")" == "$(cat "$ROOT_DIR/VERSION")" ]] || return 1
  assert_file_contains "$target/remotefalcon/.env" '^DOMAIN=existing\.example\.com$'
  assert_file_contains "$target/remotefalcon/.env" '^PUBLIC_POSTHOG_KEY=phc_test$'
  assert_file_contains "$target/remotefalcon/.env" '^PUBLIC_POSTHOG_HOST=https://eu\.i\.posthog\.com$'
  assert_file_contains "$target/remotefalcon/.env" '^MONGO_INITDB_ROOT_USERNAME=existing-user$'
  assert_file_contains "$target/remotefalcon/.env" '^MONGO_INITDB_ROOT_PASSWORD=existing-password$'
  awk '/^MONGO_APP_USERNAME=existing-app$/ { user=1 }
       /^MONGO_APP_PASSWORD=existing-app-password$/ { password=1 }
       /^MONGO_URI=/ { uri=1; ordered=(user && password) }
       END { exit !(uri && ordered) }' "$target/remotefalcon/.env" || return 1
  assert_file_contains "$target/remotefalcon/.env" '^CUSTOM_SETTING=preserved$'
  assert_file_contains "$target/remotefalcon/.env" '^VERSITYGW_PATH=/home/versitygw-volume$'
  assert_file_not_contains "$ROOT_DIR/remotefalcon/.env.example" '^VERSITYGW_PATH=.*[[:space:]]+$'
  assert_file_contains "$target/remotefalcon/.env" '^RF_IMAGE_TAG_MODE=platform$'
  [[ -f "$target/.rf-platform-rebuild-required" ]] || return 1
  assert_file_contains "$target/remotefalcon/compose.yaml" '^    image: mongo:4\.4\.29$'
  assert_file_contains "$target/remotefalcon/compose.yaml" '^    image: ghcr\.io/example/plugins-api:abc1234$'
  assert_file_contains "$target/remotefalcon/compose.yaml" '^    image: nginx:1\.31\.10$' || return 1
  assert_file_contains "$target/remotefalcon/compose.yaml" '^    image: ui:057e444$' || return 1
  assert_file_contains "$target/remotefalcon/compose.yaml" '^      context: https://github\.com/Remote-Falcon/remote-falcon-platform\.git#057e44426462af5e20d82fd0a987cfe0902d0dcf:apps/ui$'
  assert_file_contains "$target/remotefalcon/compose.yaml" 'QUARKUS_MONGODB_CONNECTION_STRING='
  cmp "$target/remotefalcon/default.conf" "$ROOT_DIR/remotefalcon/default.conf" || return 1
  [[ ! -e "$target/remotefalcon/compose.yaml.new" ]] || return 1
  [[ ! -e "$target/remotefalcon/default.conf.new" ]] || return 1
  [[ -x "$target/configure-rf.sh" ]] || return 1
  [[ -x "$target/upgrade_installation.sh" ]] || return 1
  [[ -f "$target/install-manifest.txt" ]] || return 1
  [[ -f "$target/LICENSE" ]] || return 1
  [[ ! -e "$target/minio_init.sh" ]] || return 1
  [[ ! -e "$target/revert.sh" ]] || return 1
  find "$target/remotefalcon-backups" -type f -name minio_init.sh -print -quit | grep -q . || return 1
  find "$target/remotefalcon-backups" -type f -name revert.sh -print -quit | grep -q . || return 1
  find "$target/remotefalcon-backups" -type f -path '*/remotefalcon/compose.yaml' -print -quit | grep -q . || return 1
  find "$target/remotefalcon-backups" -type f -path '*/remotefalcon/default.conf' -print -quit | grep -q . || return 1
  find "$target/remotefalcon-backups" -type f -path '*/remotefalcon/.env' -print -quit | grep -q . || return 1
}

test_release_updater_rejects_invalid_config() {
  local ws target before_env before_compose before_nginx
  ws="$(make_workspace)"
  with_mocks "$ws"
  target="$(mktemp -d "$TEST_TMP/update-invalid.XXXXXX")"
  mkdir -p "$target/remotefalcon"
  printf 'DOMAIN=existing.example.com\n' > "$target/remotefalcon/.env"
  printf 'services:\n  mongo:\n    image: mongo:4.4.29\n' > "$target/remotefalcon/compose.yaml"
  printf 'custom nginx configuration\n' > "$target/remotefalcon/default.conf"
  printf 'old\n' > "$target/VERSION"
  cp "$target/remotefalcon/.env" "$target/env.before"
  cp "$target/remotefalcon/compose.yaml" "$target/compose.before"
  cp "$target/remotefalcon/default.conf" "$target/nginx.before"
  before_env="$target/env.before"
  before_compose="$target/compose.before"
  before_nginx="$target/nginx.before"
  export MOCK_COMPOSE_CONFIG_FAIL=true

  if RF_SKIP_UPDATE_TESTS=true bash "$ROOT_DIR/update_scripts.sh" \
    --install-from "$ROOT_DIR" --target "$target" --mode update > "$target/update.out" 2>&1; then
    unset MOCK_COMPOSE_CONFIG_FAIL
    return 1
  fi
  unset MOCK_COMPOSE_CONFIG_FAIL
  cmp "$before_env" "$target/remotefalcon/.env" || return 1
  cmp "$before_compose" "$target/remotefalcon/compose.yaml" || return 1
  cmp "$before_nginx" "$target/remotefalcon/default.conf" || return 1
  assert_file_contains "$target/update.out" 'Merged Compose configuration failed validation; active configuration was not replaced'
}

test_release_updater_skips_matching_version_unless_forced() {
  local target
  target="$(make_workspace)"
  with_mocks "$target"
  cp "$ROOT_DIR/VERSION" "$target/VERSION"
  printf 'locally modified\n' > "$target/configure-rf.sh"

  RF_SKIP_UPDATE_TESTS=true bash "$ROOT_DIR/update_scripts.sh" \
    --install-from "$ROOT_DIR" --target "$target" --mode update > "$target/skip.out" || return 1

  assert_file_contains "$target/skip.out" '^Current version: ' || return 1
  assert_file_contains "$target/skip.out" '^Release version: ' || return 1
  assert_file_contains "$target/skip.out" 'no files were changed' || return 1
  assert_file_contains "$target/skip.out" "update_scripts\.sh --force" || return 1
  assert_file_contains "$target/configure-rf.sh" '^locally modified$' || return 1
  ! find "$target/remotefalcon-backups" -mindepth 1 -print -quit | grep -q . || return 1

  RF_SKIP_UPDATE_TESTS=true bash "$ROOT_DIR/update_scripts.sh" \
    --install-from "$ROOT_DIR" --target "$target" --mode update --force > "$target/force.out" || return 1

  assert_file_contains "$target/force.out" 'Reinstalling release .* because --force was specified' || return 1
  cmp "$target/configure-rf.sh" "$ROOT_DIR/configure-rf.sh" || return 1
  find "$target/remotefalcon-backups" -type f -name configure-rf.sh -print -quit | grep -q . || return 1
}

run_test "bash syntax for managed scripts" test_bash_syntax
run_test "shared_functions.sh parses env and edits compose safely" test_shared_functions
run_test "shared_functions.sh reads current RF image tag" test_get_current_version
run_test "sync_repo_secrets.sh syncs transformed build secrets" test_sync_repo_secrets
run_test "run_workflow.sh triggers a mocked single-service build" test_run_workflow
run_test "run_workflow.sh triggers mocked multi-service pinned builds" test_run_workflow_multi_service_pinned
run_test "run_workflow.sh triggers a mocked all-service build" test_run_workflow_no_args
run_test "run_workflow.sh rejects invalid service arguments" test_run_workflow_invalid_argument
run_test "run_workflow.sh restores a failed deployment" test_run_workflow_rolls_back_failed_deploy
run_test "shared_functions.sh hides secrets in output" test_print_env_redacts_secrets
run_test "health_check.sh fails without .env" test_health_check_missing_env_fails
run_test "health_check.sh supplies the Compose .env file" test_health_check_passes_compose_env_file
run_test "health_check.sh ignores stale log errors" test_health_check_uses_recent_logs
run_test "health_check.sh diagnoses an unknown VersityGW access key" test_health_check_detects_unknown_s3_access_key
run_test "targeted health checks isolate the selected service" test_targeted_health_check
run_test "Quarkus runtime migration is targeted and idempotent" test_quarkus_environment_migration
run_test "control-panel runtime migration is targeted and idempotent" test_control_panel_environment_migration
run_test "image upgrades check only their service and roll back on HTTP failure" test_update_targeted_health_and_rollback
run_test "update_containers.sh supports mocked dry-run checks" test_update_containers_dry_run
run_test "update_containers.sh repairs Mongo credential order on existing installs" test_update_containers_repairs_mongo_env_order
run_test "update_containers.sh rejects a full /tmp before container checks" test_update_containers_rejects_full_tmp
run_test "infrastructure updates pull published images without local builds" test_infrastructure_updates_pull_published_images
run_test "local UI builds require enough guest-visible memory" test_ui_build_memory_uses_guest_visible_total
run_test "public applications deploy as one coordinated group" test_public_applications_deploy_as_a_coordinated_group
run_test "public images use the platform SHA before env migration" test_public_images_use_platform_sha_without_migrated_env
run_test "setup_cloudflare.sh completes with mocked Cloudflare API" test_setup_cloudflare
run_test "mongo_init.sh rotates defaults and creates a scoped application user" test_mongo_init_rotates_defaults_and_creates_app_user
run_test "mongo_init.sh preserves a custom root password" test_mongo_init_preserves_custom_root_password
run_test "mongo_init.sh recovers an interrupted root rotation" test_mongo_init_recovers_interrupted_root_rotation
run_test "versitygw_init.sh initializes mocked S3 resources" test_versitygw_init
run_test "versitygw_init.sh fails when bucket creation fails" test_versitygw_init_fails_when_bucket_creation_fails
run_test "MinIO migration verifies objects and preserves source data" test_minio_migration_preserves_source
run_test "MinIO migration recreates a missing legacy container" test_minio_migration_recreates_missing_container
run_test "MinIO migration preserves its volume when the temporary server fails" test_minio_migration_preserves_volume_when_temporary_server_fails
run_test "health_check.sh reports an empty S3 bucket" test_health_check_empty_s3_bucket
run_test "health_check.sh fails when the S3 bucket is missing" test_health_check_requires_s3_bucket
run_test "configure-rf.sh exposes expected CLI help" test_configure_rf_help
run_test "configure-rf.sh offers a targeted PostHog rebuild for an existing installation" test_configure_existing_posthog_rebuild
run_test "noninteractive input does not imply approval" test_noninteractive_approval_is_explicit
run_test "TUI yes/no dialogs remain visible inside command substitution" test_tui_yesno_dialog_remains_visible
run_test "Cloudflare guidance is included in the secure token prompt" test_cloudflare_guidance_is_in_secure_token_prompt
run_test "TUI combines optional and review decisions with their summaries" test_tui_combines_summary_review_and_decisions
run_test "TUI validation errors remain visible before retrying" test_tui_validation_errors_remain_visible
run_test "execution plan numbers only the actions that apply" test_execution_plan_numbers_only_present_actions
run_test "TUI Cancel exits validated prompts without showing a validation error" test_tui_cancel_stops_validated_input
run_test "default required values enter configuration without an extra prompt" test_default_required_values_enter_configuration_directly
run_test "TUI setup guidance is clear and actionable" test_configure_tui_guidance_is_actionable
run_test "secret prompts display masked input progress" test_secret_input_displays_masked_progress
run_test "configure-rf.sh preserves the legacy viewer key and rotates only the active user key" test_configure_preserves_legacy_viewer_key_and_rotates_user_key_only
run_test "configure-rf.sh writes env changes atomically and safely" test_configure_atomic_env_writer
run_test "configure-rf.sh has no archived updater" test_configure_rf_has_no_archived_updater
run_test "fresh installs validate deployed services individually" test_fresh_install_checks_each_deployed_service
run_test "fresh storage is initialized and required by health checks" test_fresh_storage_is_initialized_and_required
run_test "noninteractive MongoDB updates stay on the current major" test_noninteractive_mongo_upgrade_stays_on_current_major
run_test "non-AVX x86-64 hosts pin MongoDB before startup" test_non_avx_mongo_is_pinned_before_start
run_test "compose supplies current platform runtime configuration" test_current_platform_runtime_configuration
run_test "fresh infrastructure images resolve latest and become pinned" test_fresh_infrastructure_images_are_resolved_and_pinned
run_test "infrastructure latest tags can be pinned to detected versions" test_infrastructure_latest_tags_can_be_pinned
if [[ "${RF_RELEASE_PAYLOAD_TESTS:-false}" != true ]]; then
  run_test "CI uses pinned actions and static validators" test_ci_has_pinned_static_validation
  run_test "public backend workflow publishes one coordinated multi-platform release" test_public_backend_workflow_is_multiarch_and_coordinated
  run_test "upstream Docker ARG monitor detects build-contract drift" test_upstream_arg_monitor_detects_contract_drift
fi
run_test "fresh deployment harness has guarded update and build modes" test_fresh_deployment_harness_safety
if [[ "${RF_RELEASE_PAYLOAD_TESTS:-false}" != true ]]; then
  run_test "release archive excludes documentation assets" test_release_archive_excludes_documentation
  run_test "GitHub releases use the documented version notes" test_github_release_uses_documented_notes
fi
run_test "installation manifest drives managed and retired files" test_install_manifest_is_authoritative
run_test "upgrade installer discovers an existing installation" test_upgrade_installer_discovers_installation
run_test "installer stops before the existing upgrader when release validation fails" test_installer_stops_when_release_update_fails
run_test "upgrade installs jq and reports installation failure" test_upgrade_installs_required_jq
run_test "legacy upgrades run the safe transition in order" test_legacy_upgrade_is_orchestrated
run_test "legacy upgrades rebuild all platform images in one workflow" test_legacy_upgrade_rebuilds_platform_images_as_one_workflow
run_test "legacy upgrades can migrate to public images and disable private workflows" test_legacy_upgrade_can_migrate_to_public_images
run_test "legacy upgrades handle missing Docker group access" test_upgrade_handles_missing_docker_group_access
run_test "fresh AMD64 and ARM64 installs use public backends and a local UI" test_fresh_public_install_uses_hybrid_images
run_test "PostHog relay separates assets and ingest while preserving visitor IP" test_posthog_relay_uses_assets_ingest_and_visitor_ip
run_test "PostHog UI source context is managed only when analytics is enabled" test_posthog_ui_source_context_is_managed_only_when_enabled
run_test "remote deployments validate built services before the full stack" test_remote_deploy_checks_built_services_before_full_stack
run_test "release updater merges live values into current configuration" test_release_updater_merges_live_config
run_test "installer preserves image pins when pointed at an existing installation" test_release_updater_merges_live_config install
run_test "release updater leaves live configuration unchanged after validation failure" test_release_updater_rejects_invalid_config
run_test "release updater skips matching versions unless forced" test_release_updater_skips_matching_version_unless_forced

echo
echo "Passed: $PASS_COUNT"
echo "Failed: $FAIL_COUNT"

if [[ "$FAIL_COUNT" -ne 0 ]]; then
  exit 1
fi

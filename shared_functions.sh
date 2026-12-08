#!/bin/bash

# SHARED_FUNCTIONS_VERSION=2026.12.8.1

# ========== START Shared Config ==========
# Configuration variables that are re-used across multiple scripts
# Get the directory where the script is located and set the RF directory to 'remotefalcon'
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RF_DIR="remotefalcon"
WORKING_DIR="$SCRIPT_DIR/$RF_DIR"
BACKUP_DIR="$SCRIPT_DIR/remotefalcon-backups"
COMPOSE_FILE="$WORKING_DIR/compose.yaml"
ENV_FILE="$WORKING_DIR/.env"
HEALTH_CHECK_SCRIPT="$SCRIPT_DIR/health_check.sh"
REMOTE_FALCON_PLATFORM_REPO="Remote-Falcon/remote-falcon-platform"
REMOTE_FALCON_PLATFORM_GIT_URL="https://github.com/${REMOTE_FALCON_PLATFORM_REPO}.git"
REMOTE_FALCON_APPS_DIR="apps"
DEFAULT_RF_BACKEND_IMAGE_REPO="ne0n09/cloudflared-remotefalcon"
RF_BACKEND_IMAGE_REPO="${RF_BACKEND_IMAGE_REPO:-$DEFAULT_RF_BACKEND_IMAGE_REPO}"
RF_IMAGE_TAG_MODE="${RF_IMAGE_TAG_MODE:-app}"
RF_BACKEND_SERVICES=(plugins-api control-panel viewer external-api)
MONGO_NO_AVX_VERSION="4.4.29"
POSTHOG_UI_SOURCE_ROOT="$WORKING_DIR/.posthog-ui-source"
LEGACY_POSTHOG_UI_COMPOSE_CONTEXT='${UI_BUILD_CONTEXT:-./remote-falcon-platform/apps/ui}'

# Used to store .env variables
declare -gA existing_env_vars
declare -ga original_keys

# ========== Color Codes ==========
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# ========== END Shared Config ==========
# ========== START Shared Functions ==========
# Run health check script if argument 'health' is passed
health_check() {
  local health="$1"
  if [[ -x "$HEALTH_CHECK_SCRIPT" && $health == "health" ]]; then
    "$HEALTH_CHECK_SCRIPT"
  fi
}

check_compose_exists() {
  if [[ ! -f "$COMPOSE_FILE" ]]; then
    echo -e "${RED}❌ Error: $COMPOSE_FILE not found.${NC}"
    exit 1
  fi
}

check_env_exists() {
  if [[ ! -f "$ENV_FILE" ]]; then
    echo -e "${RED}❌ Error: $ENV_FILE not found.${NC}"
    exit 1
  fi
}

# ====== Parse a .env File ======
# Usage: parse_env [filename] 
parse_env() {
  local env_file="${1:-$ENV_FILE}"
  original_keys=() # Reset if re-parsing

  if [[ ! -f "$env_file" ]]; then
    echo -e "${RED}❌ .env file not found: $env_file${NC}"
    return 1
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^\s*# || -z "$line" ]] && continue # Skip comments and empty lines

    # Split the line into key and value
    local key="${line%%=*}"
    local value="${line#*=}"

    [[ "$key" == "$value" ]] && value=""

    existing_env_vars["$key"]="$value"
    original_keys+=("$key")

    export "$key"="$value" # Export the variable for auto-completion
  done < "$env_file"
}
# Return the configured UI build context without expanding Compose variables.
get_ui_build_context() {
  awk '
    /^[[:space:]]{2}ui:/ { in_ui=1; next }
    in_ui && /^[[:space:]]{2}[A-Za-z0-9_-]+:/ { exit }
    in_ui && /^[[:space:]]+context:[[:space:]]*/ {
      sub(/^[[:space:]]*context:[[:space:]]*/, "")
      print
      exit
    }
  ' "$COMPOSE_FILE"
}

set_ui_build_context() {
  local context="$1" candidate
  candidate=$(mktemp "${COMPOSE_FILE}.ui-context.XXXXXX") || return 1
  if ! awk -v context="$context" '
    /^[[:space:]]{2}ui:/ { in_ui=1; print; next }
    in_ui && /^[[:space:]]{2}[A-Za-z0-9_-]+:/ { in_ui=0 }
    in_ui && /^[[:space:]]+context:[[:space:]]*/ {
      match($0, /^[[:space:]]*/)
      print substr($0, RSTART, RLENGTH) "context: " context
      in_ui=0
      replaced=1
      next
    }
    { print }
    END { if (!replaced) exit 1 }
  ' "$COMPOSE_FILE" > "$candidate"; then
    rm -f -- "$candidate"
    return 1
  fi
  mv -f -- "$candidate" "$COMPOSE_FILE"
}

posthog_relay_enabled() {
  [[ -n "${PUBLIC_POSTHOG_KEY:-}" && -n "${PUBLIC_POSTHOG_HOST:-}" ]]
}

validate_posthog_relay_config() {
  if [[ -n "${PUBLIC_POSTHOG_KEY:-}" && -z "${PUBLIC_POSTHOG_HOST:-}" ]]; then
    echo -e "${RED}❌ PUBLIC_POSTHOG_HOST is required when PUBLIC_POSTHOG_KEY is configured.${NC}" >&2
    return 1
  fi

  [[ -z "${PUBLIC_POSTHOG_KEY:-}" ]] && return 0
  case "$PUBLIC_POSTHOG_HOST" in
    https://us.i.posthog.com|us.i.posthog.com|https://eu.i.posthog.com|eu.i.posthog.com)
      return 0
      ;;
    *)
      echo -e "${RED}❌ PUBLIC_POSTHOG_HOST must be the US or EU PostHog Cloud ingestion host (for example, https://us.i.posthog.com).${NC}" >&2
      return 1
      ;;
  esac
}

posthog_ui_source_transition_needed() {
  local context source_key source_dir source_file metadata_ref=""
  context=$(get_ui_build_context) || return 0

  if ! posthog_relay_enabled; then
    [[ "$context" == ./.posthog-ui-source/*/apps/ui ]]
    return
  fi

  [[ "$context" == ./.posthog-ui-source/*/apps/ui ]] || return 0
  source_key="${context#./.posthog-ui-source/}"
  source_key="${source_key%/apps/ui}"
  source_dir="$POSTHOG_UI_SOURCE_ROOT/$source_key"
  source_file="$source_dir/apps/ui/src/utils/analytics/posthogOptions.js"
  [[ -f "$source_dir/.platform-ref" ]] && metadata_ref=$(<"$source_dir/.platform-ref")
  [[ -n "$metadata_ref" && -f "$source_file" ]] || return 0
  grep -Fq "api_host: '/rf-relay'" "$source_file" || return 0
  return 1
}

remove_managed_posthog_ui_path() {
  local path="$1"
  case "$path" in
    "$POSTHOG_UI_SOURCE_ROOT"/*|"$WORKING_DIR"/.posthog-ui-source.*)
      rm -rf -- "$path"
      ;;
    *)
      echo "Refusing to remove unexpected PostHog UI path: $path" >&2
      return 1
      ;;
  esac
}

prepare_posthog_ui_source() {
  local context ref="" source_key source_dir compose_context metadata_ref=""
  local source_file temp_dir archive

  validate_posthog_relay_config || return 1
  context=$(get_ui_build_context) || return 1

  if ! posthog_relay_enabled; then
    if [[ "$context" == ./.posthog-ui-source/*/apps/ui ]]; then
      source_key="${context#./.posthog-ui-source/}"
      source_key="${source_key%/apps/ui}"
      [[ -f "$POSTHOG_UI_SOURCE_ROOT/$source_key/.platform-ref" ]] &&
        metadata_ref=$(<"$POSTHOG_UI_SOURCE_ROOT/$source_key/.platform-ref")
      [[ -n "$metadata_ref" ]] || {
        echo "Cannot restore the upstream UI context: managed source metadata is missing." >&2
        return 1
      }
      update_rf_build_context ui "$metadata_ref"
    fi
    return 0
  fi

  case "$context" in
    "${REMOTE_FALCON_PLATFORM_GIT_URL}"\#*:"${REMOTE_FALCON_APPS_DIR}"/ui)
      ref="${context#*#}"
      ref="${ref%:"${REMOTE_FALCON_APPS_DIR}"/ui}"
      ;;
    ./.posthog-ui-source/*/apps/ui)
      source_key="${context#./.posthog-ui-source/}"
      source_key="${source_key%/apps/ui}"
      if [[ -f "$POSTHOG_UI_SOURCE_ROOT/$source_key/.platform-ref" ]]; then
        ref=$(<"$POSTHOG_UI_SOURCE_ROOT/$source_key/.platform-ref")
      fi
      ;;
    ./remote-falcon-platform/apps/ui|"$LEGACY_POSTHOG_UI_COMPOSE_CONTEXT")
      if [[ -d "$WORKING_DIR/remote-falcon-platform/.git" ]]; then
        ref=$(git -C "$WORKING_DIR/remote-falcon-platform" rev-parse HEAD 2>/dev/null || true)
      fi
      ;;
    *)
      echo "Cannot enable the managed PostHog relay for unsupported UI context: $context" >&2
      return 1
      ;;
  esac
  [[ -n "$ref" && "$ref" =~ ^[A-Za-z0-9._/-]+$ && "$ref" != *..* ]] || {
    echo "Invalid Remote Falcon UI ref: $ref" >&2
    return 1
  }

  source_key="${ref//\//_}"
  source_dir="$POSTHOG_UI_SOURCE_ROOT/$source_key"
  compose_context="./.posthog-ui-source/$source_key/apps/ui"
  source_file="$source_dir/apps/ui/src/utils/analytics/posthogOptions.js"
  if [[ -f "$source_dir/.platform-ref" && "$(<"$source_dir/.platform-ref")" == "$ref" && -f "$source_file" ]] &&
     grep -Fq "api_host: '/rf-relay'" "$source_file"; then
    set_ui_build_context "$compose_context"
    return
  fi

  temp_dir=$(mktemp -d "$WORKING_DIR/.posthog-ui-source.XXXXXX") || return 1
  archive="$temp_dir/platform.tar.gz"
  echo -e "${BLUE}⬇️ Preparing Remote Falcon UI source $ref for the PostHog relay...${NC}"
  if ! curl -fsSL --retry 3 \
      "https://github.com/${REMOTE_FALCON_PLATFORM_REPO}/archive/${ref}.tar.gz" \
      -o "$archive" ||
     ! mkdir "$temp_dir/source" ||
     ! tar -xzf "$archive" -C "$temp_dir/source" --strip-components=1; then
    remove_managed_posthog_ui_path "$temp_dir"
    return 1
  fi
  rm -f -- "$archive"

  source_file="$temp_dir/source/apps/ui/src/utils/analytics/posthogOptions.js"
  if [[ ! -f "$source_file" ]] ||
     [[ $(grep -Fc "api_host: 'https://remotefalcon.com/rf-relay'" "$source_file") -ne 1 ]]; then
    echo "Upstream posthogOptions.js no longer has the expected relay setting; refusing an unsafe source rewrite." >&2
    remove_managed_posthog_ui_path "$temp_dir"
    return 1
  fi
  sed -i "s#api_host: 'https://remotefalcon.com/rf-relay'#api_host: '/rf-relay'#" "$source_file"
  printf '%s\n' "$ref" > "$temp_dir/source/.platform-ref"

  mkdir -p -- "$POSTHOG_UI_SOURCE_ROOT"
  if [[ -e "$source_dir" ]]; then
    remove_managed_posthog_ui_path "$source_dir" || {
      remove_managed_posthog_ui_path "$temp_dir"
      return 1
    }
  fi
  if ! mv -- "$temp_dir/source" "$source_dir"; then
    remove_managed_posthog_ui_path "$temp_dir"
    return 1
  fi
  rmdir -- "$temp_dir"
  set_ui_build_context "$compose_context"
}

# ====== Print the Parsed Env Variables ======
# parse_env preserves raw templates for editing. Let Compose resolve those
# templates from the file rather than overriding them with exported raw values.
rf_compose() {
  local key arg status original_compose="" prepare_ui=false saw_build=false
  local -a command=(env)
  for arg in "$@"; do
    [[ "$arg" == "build" ]] && saw_build=true
    [[ "$saw_build" == true && "$arg" == "ui" ]] && prepare_ui=true
  done
  if [[ "$prepare_ui" == true ]]; then
    original_compose=$(mktemp "${COMPOSE_FILE}.before-ui-build.XXXXXX") || return 1
    cp -- "$COMPOSE_FILE" "$original_compose" || { rm -f -- "$original_compose"; return 1; }
    if ! prepare_posthog_ui_source; then
      cp -- "$original_compose" "$COMPOSE_FILE"
      rm -f -- "$original_compose"
      return 1
    fi
  fi
  for key in "${original_keys[@]}"; do
    [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && command+=(-u "$key")
  done
  "${command[@]}" docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" "$@"
  status=$?
  if [[ "$prepare_ui" == true ]]; then
    if (( status != 0 )); then
      cp -- "$original_compose" "$COMPOSE_FILE"
    fi
    rm -f -- "$original_compose"
  fi
  return "$status"
}

display_env_value() {
  local key="$1" value="$2"
  case "$key" in
    *TOKEN*|*PAT*|*PASSWORD*|*SECRET*|*PRIVATE*|*JWT*|*KEY*) printf '[redacted]' ;;
    *) printf '%s' "$value" ;;
  esac
}

print_env() {
  echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  for key in "${original_keys[@]}"; do
    echo -e "${BLUE}🔹 $key${NC}=$(display_env_value "$key" "${existing_env_vars[$key]}")"
  done
  echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
}

select_mongo_query_credentials() {
  if [[ -n "${MONGO_APP_USERNAME:-}" && -n "${MONGO_APP_PASSWORD:-}" && "$MONGO_APP_PASSWORD" != "change-me" ]]; then
    MONGO_QUERY_USERNAME="$MONGO_APP_USERNAME"
    MONGO_QUERY_PASSWORD="$MONGO_APP_PASSWORD"
    MONGO_QUERY_AUTH_DATABASE="remote-falcon"
  else
    MONGO_QUERY_USERNAME="$MONGO_INITDB_ROOT_USERNAME"
    MONGO_QUERY_PASSWORD="$MONGO_INITDB_ROOT_PASSWORD"
    MONGO_QUERY_AUTH_DATABASE="admin"
  fi
}

# Compose expands .env values in file order. Move only credential definitions
# that occur after MONGO_URI and preserve the literal values.
repair_mongo_env_order() {
  local candidate backup status=0
  candidate=$(mktemp "${ENV_FILE}.mongo-order.XXXXXX") || return 1
  awk '
    { lines[NR]=$0 }
    /^MONGO_URI=/ && !uri { uri=NR }
    /^MONGO_APP_(USERNAME|PASSWORD)=/ && uri { late[++count]=NR; moved[NR]=1 }
    END {
      if (!count) exit 3
      for (i=1; i<=NR; i++) {
        if (i == uri)
          for (j=1; j<=count; j++) print lines[late[j]]
        if (!(i in moved)) print lines[i]
      }
    }
  ' "$ENV_FILE" > "$candidate" || status=$?
  if (( status != 0 )); then
    rm -f -- "$candidate"
    # awk exits with 3 when there are no misplaced definitions.
    [[ "$status" == 3 ]]
    return
  fi

  if ! mkdir -m 700 -p "$BACKUP_DIR" ||
     ! backup=$(mktemp "$BACKUP_DIR/.env.before-mongo-order.XXXXXX") ||
     ! cp -- "$ENV_FILE" "$backup" ||
     ! mv -f -- "$candidate" "$ENV_FILE"; then
    rm -f -- "$candidate"
    return 1
  fi
  printf 'Reordered MongoDB credentials in %s. Backup: %s\n' "$ENV_FILE" "$backup"
}

# Backup the existing .env/compose.yaml file in case roll-back is needed
backup_file() {
  local file_path="$1"
  local filename
  filename=$(basename "$file_path")

  timestamp=$(date +'%Y-%m-%d_%H-%M-%S')
  if [[ ! -d "$BACKUP_DIR" ]]; then
    echo -e "${YELLOW}⚠️ Directory '$BACKUP_DIR' does not exist. Creating it in $SCRIPT_DIR...${NC}"
    mkdir -m 700 -p "$BACKUP_DIR"
  fi
  chmod 700 "$BACKUP_DIR"
  (umask 077; cp "$file_path" "$BACKUP_DIR/$filename.backup-$timestamp")
  chmod 600 "$BACKUP_DIR/$filename.backup-$timestamp"
  echo -e "${GREEN}✔ Backed up $file_path to $BACKUP_DIR/$filename.backup-$timestamp${NC}"
}

# Function to backup the MongoDB database
backup_mongo() {
  local service_name="$1"
  local container_name

  container_name="$(get_container_name "$service_name")"

  # Load environment variables from .env file
  if [[ -f "$ENV_FILE" ]]; then
    parse_env
  else
    echo -e "${RED}❌ Error: $ENV_FILE not found.${NC}"
    exit 1
  fi

  # Check required variables
  if [[ -z "$MONGO_PATH" ]]; then
    echo -e "${RED}❌ Error: MONGO_PATH not set in the .env file.${NC}"
    exit 1
  fi

  if [[ -z "$MONGO_URI" ]]; then
    echo -e "${RED}❌ Error: MONGO_URI not set in the .env file.${NC}"
    exit 1
  fi

  # Validate MONGO_URI format
  if [[ ! "$MONGO_URI" =~ ^mongodb:\/\/[^:@]+:[^:@]+@[^:\/]+:[0-9]+\/[^?]+(\?.*)?$ ]]; then
    echo -e "${RED}❌ Error: MONGO_URI is not in the valid format (mongodb://user:pass@host:27017/dbname?authSource=admin).${NC}"
    exit 1
  fi

  # Extract DB name from MONGO_URI
  local db_name
  db_name="${MONGO_URI##*/}"
  db_name="${db_name%%\?*}"

  # Wait for MongoDB authentication readiness
  echo -e "${CYAN}⏳ Waiting for MongoDB to become ready...${NC}"

  local retries=30
  local count=0

  until docker exec "$container_name" mongosh \
    --quiet \
    -u "$MONGO_INITDB_ROOT_USERNAME" \
    -p "$MONGO_INITDB_ROOT_PASSWORD" \
    --authenticationDatabase admin \
    --eval "db.adminCommand('ping')" >/dev/null 2>&1; do

    ((count++))

    if (( count >= retries )); then
      echo -e "${RED}❌ MongoDB failed to become ready.${NC}"
      exit 1
    fi

    sleep 2
  done

  echo -e "${GREEN}✔ MongoDB is ready.${NC}"

  # Skip backup if database does not exist yet
  if ! docker exec "$container_name" mongosh \
    --quiet \
    -u "$MONGO_INITDB_ROOT_USERNAME" \
    -p "$MONGO_INITDB_ROOT_PASSWORD" \
    --authenticationDatabase admin \
    --eval "db.getMongo().getDBNames().includes('$db_name')" |
    grep -q true; then

    echo -e "${YELLOW}⚠️ Database '$db_name' does not exist yet. Skipping backup.${NC}"
    return 0
  fi

  # Create backup filename
  local mongo_backup_file
  mongo_backup_file="$BACKUP_DIR/mongo_${CURRENT_VERSION}_${db_name}_backup_$(date +'%Y-%m-%d_%H-%M-%S').gz"

  echo -e "${CYAN}Creating backup of the '$db_name' database from container '$service_name'...${NC}"

  # Create MongoDB dump
  if ! docker exec "$container_name" mongodump \
    --archive=/tmp/backup.archive \
    --gzip \
    --db "$db_name" \
    --username "$MONGO_INITDB_ROOT_USERNAME" \
    --password "$MONGO_INITDB_ROOT_PASSWORD" \
    --authenticationDatabase admin; then

    echo -e "${RED}❌ mongodump failed.${NC}"
    exit 1
  fi

  # Copy backup archive from container
  if ! docker cp \
    "$container_name:/tmp/backup.archive" \
    "$mongo_backup_file"; then

    echo -e "${RED}❌ Failed to copy backup archive from container.${NC}"

    docker exec "$container_name" rm -f /tmp/backup.archive >/dev/null 2>&1

    exit 1
  fi

  # Confirm completion
  if [[ -f "$mongo_backup_file" ]]; then
    echo -e "${GREEN}✔ Mongo DB '$db_name' backed up to:${NC} $mongo_backup_file"

    # Cleanup temp archive inside container
    docker exec "$container_name" rm -f /tmp/backup.archive >/dev/null 2>&1
  else
    echo -e "${RED}❌ Backup failed. Backup archive was not created.${NC}"
    exit 1
  fi
}

# Validate GitHub user, accepts the GITHUB_PAT as an argument
validate_github_user() {
  local github_pat="$1"
  echo -e "🔍 Validating GitHub authentication..."

  # Ensure GitHub CLI is authenticated by trying to use the GITHUB_PAT from .env
  if ! gh auth status &>/dev/null; then
    if [[ -n "${github_pat:-}" ]]; then
      echo "🔑 Logging into GitHub CLI using GITHUB_PAT from .env..."

      # Logout first (quiet, ignore errors if not logged in)
      gh auth logout --hostname github.com &>/dev/null || true

      if ! echo "$github_pat" | gh auth login --with-token 2>/tmp/gh_login_err; then
        echo -e "${RED}❌ GitHub CLI login failed.${NC}"
        cat /tmp/gh_login_err
        return 1
      fi
    else
      echo -e "${RED}❌ Unable to login to GitHub CLI or GITHUB_PAT is not set in .env.${NC}"
      echo -e "You can authenticate the GitHub CLI by running: ${CYAN}gh auth login${NC}"
      return 1
    fi
  fi

  # Get GitHub username
  GH_USER=$(gh api user --jq '.login' 2>/dev/null)
  if [[ -z "$GH_USER" ]]; then
    echo -e "${RED}❌ GitHub username not detected from 'gh api user'.${NC}"
    return 1
  fi

  echo -e "${GREEN}✔ GitHub authentication for user '$GH_USER' validated successfully.${NC}"
  return 0
}

# Validate GitHub repo, must be done after validate_github_user
validate_github_repo() {
  local target_repo="$1"  # GitHub repo in format username/repo
  echo -e "🔍 Validating GitHub repository '$target_repo' access..."

  # Validate target repo exists
  if ! gh repo view "$target_repo" >/dev/null 2>&1; then
    echo -e "${RED}❌ GitHub repository '$target_repo' does not exist or you do not have access.${NC}"
    return 1
  fi
  echo -e "${GREEN}✔ GitHub repository '$target_repo' access validated successfully.${NC}"
  return 0
}

# Validate Docker user, must be done after validate_github_user
validate_docker_user() {
  echo -e "🔍 Validating GHCR login..."

  # Get GitHub username, username is required for Docker login
  GH_USER=$(gh api user --jq '.login' 2>/dev/null)
  if [[ -z "$GH_USER" ]]; then
    echo -e "${RED}❌ GitHub username not detected from 'gh api user'.${NC}"
    return 1
  fi

  # Attempt Docker login to GHCR
  echo "$GITHUB_PAT" | docker login ghcr.io -u "$GH_USER" --password-stdin >/dev/null 2>&1
  if [[ $? -ne 0 ]]; then
    echo -e "${RED}❌ Docker login to ghcr.io failed for user $GH_USER. Are you missing GITHUB_PAT in $ENV_FILE?${RED}"
    return 1
  fi

  echo -e "${GREEN}✔ GHCR login validated successfully.${NC}"
  return 0
}

# Updates the VERSION in the .env file so you can see the current version on the RF control panel
update_rf_version() {
  NEW_VERSION=$(date +'%Y.%m.%-d')
  if [[ -f "$ENV_FILE" ]]; then
    if grep -q "^VERSION=" "$ENV_FILE"; then
      sed -i "s/^VERSION=.*/VERSION=$NEW_VERSION/" "$ENV_FILE"
    else
      echo "VERSION=$NEW_VERSION" >> "$ENV_FILE"
    fi
    return 0
  else
    echo -e "${RED}❌ update_rf_version error: $ENV_FILE not found.${NC}"
    return 1
  fi
}

# Return success when the service is one of the public Remote Falcon backends.
is_rf_backend_service() {
  local service_name="$1"
  [[ " ${RF_BACKEND_SERVICES[*]} " == *" ${service_name} "* ]]
}

# The public image workflow publishes linux/amd64 and linux/arm64 images.
public_backend_images_supported() {
  is_amd64_cpu || is_arm64_cpu
}

# Local UI builds need a VM configured with at least 4 GiB. Linux reports
# slightly less than the configured amount, so require 3.5 GiB guest-visible
# memory while still rejecting VMs ballooned down near a 1 GiB minimum.
check_ui_build_memory() {
  local required_kib=$((3584 * 1024))
  local memory_kib="${RF_UI_BUILD_MEMORY_KIB_OVERRIDE:-}"
  local memory_mib

  if [[ -z "$memory_kib" && -r /proc/meminfo ]]; then
    memory_kib=$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo)
  fi
  if [[ ! "$memory_kib" =~ ^[0-9]+$ ]]; then
    echo -e "${RED}❌ Unable to detect guest-visible memory required for the local UI build.${NC}" >&2
    return 1
  fi

  memory_mib=$((memory_kib / 1024))
  if (( memory_kib < required_kib )); then
    echo -e "${RED}❌ Local UI build requires a VM with 4 GiB assigned and at least 3584 MiB visible to Linux; only ${memory_mib} MiB is visible.${NC}" >&2
    echo "If memory ballooning is enabled, temporarily raise the VM's minimum memory before retrying." >&2
    echo "No image-builder workflows, configuration, images, or containers were changed by this memory check." >&2
    return 1
  fi
  return 0
}

# Print the GHCR repository used by a service, or print nothing for local builds.
image_repository_for_service() {
  local service_name="$1"

  if github_workflow_builds_configured; then
    printf '%s\n' "$REPO"
  elif is_rf_backend_service "$service_name" && public_backend_images_supported; then
    printf '%s\n' "$RF_BACKEND_IMAGE_REPO"
  fi
}

service_uses_registry_image() {
  [[ -n "$(image_repository_for_service "$1")" ]]
}

# Function to select public backend images, a legacy private builder, or local images.
update_compose_image_path() {
  local containers=("plugins-api" "control-panel" "viewer" "ui" "external-api")
  local before after service prefix

  # Store hash before modifications
  before=$(md5sum "$COMPOSE_FILE")

  for service in "${containers[@]}"; do
    prefix=""
    if github_workflow_builds_configured; then
      prefix='ghcr.io/${REPO}/'
    elif is_rf_backend_service "$service" && public_backend_images_supported; then
      prefix='ghcr.io/${RF_BACKEND_IMAGE_REPO:-ne0n09/cloudflared-remotefalcon}/'
    fi

    # Normalize unprefixed, public, and legacy private image references.
    sed -i -E "s|(^[[:space:]]*image:[[:space:]]*\"?)([^\"[:space:]]*/)*(${service}:[^\"[:space:]]+)(\"?)|\1${prefix}\3\4|" "$COMPOSE_FILE"
  done

  # Store hash after modifications
  after=$(md5sum "$COMPOSE_FILE")

  # Only display message if changes occurred
  if [[ "$before" != "$after" ]]; then
    if github_workflow_builds_configured; then
      echo -e "${BLUE}🐙 REPO is configured, 'ghcr.io/\${REPO}/' image: prefixes updated in $COMPOSE_FILE.${NC}"
    elif public_backend_images_supported; then
      echo -e "${BLUE}🐳 Public AMD64/ARM64 backend image paths were applied; the UI remains a local build.${NC}"
    else
      echo -e "${BLUE}🐳 Public backend images are unavailable on this architecture; local image paths were applied.${NC}"
    fi
  fi
}

# Function to check whether GitHub workflow builds are configured
github_workflow_builds_configured() {
  [[ -n "${REPO:-}" && "$REPO" != "username/repo" && "$REPO" =~ ^[a-z0-9._-]+/[a-z0-9._-]+$ && -n "${GITHUB_PAT:-}" ]]
}

# Function to detect ARM CPUs, including unsupported 32-bit variants.
is_arm_cpu() {
  local arch=""

  if command -v uname >/dev/null 2>&1; then
    arch="$(uname -m 2>/dev/null || true)"
  fi

  if [[ -z "$arch" ]] && command -v lscpu >/dev/null 2>&1; then
    arch="$(lscpu 2>/dev/null | awk -F: '/Architecture/ {gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  fi

  arch="${arch,,}"
  [[ "$arch" =~ ^(arm|armv[0-9].*|aarch64|arm64)$ ]]
}

# Return success only for the 64-bit ARM architecture published by the public workflow.
is_arm64_cpu() {
  local arch=""

  if command -v uname >/dev/null 2>&1; then
    arch="$(uname -m 2>/dev/null || true)"
  fi

  if [[ -z "$arch" ]] && command -v lscpu >/dev/null 2>&1; then
    arch="$(lscpu 2>/dev/null | awk -F: '/Architecture/ {gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  fi

  arch="${arch,,}"
  [[ "$arch" == "aarch64" || "$arch" == "arm64" ]]
}

# Return success only on the architecture published by the public workflow.
is_amd64_cpu() {
  local arch=""

  if command -v uname >/dev/null 2>&1; then
    arch="$(uname -m 2>/dev/null || true)"
  fi

  if [[ -z "$arch" ]] && command -v lscpu >/dev/null 2>&1; then
    arch="$(lscpu 2>/dev/null | awk -F: '/Architecture/ {gsub(/[[:space:]]/, "", $2); print $2; exit}')"
  fi

  arch="${arch,,}"
  [[ "$arch" == "x86_64" || "$arch" == "amd64" ]]
}

# Return success when an x86-64 host exposes the AVX CPU flag. The override is
# intended for deterministic tests and diagnostics; an explicitly empty value
# represents a CPU without AVX support.
cpu_supports_avx() {
  local flags=""

  if [[ -n "${RF_CPU_FLAGS_OVERRIDE+x}" ]]; then
    flags="$RF_CPU_FLAGS_OVERRIDE"
  elif [[ -r /proc/cpuinfo ]]; then
    flags="$(awk -F: 'tolower($1) ~ /^[[:space:]]*flags[[:space:]]*$/ {print tolower($2); exit}' /proc/cpuinfo)"
  elif command -v lscpu >/dev/null 2>&1; then
    flags="$(lscpu 2>/dev/null | awk -F: 'tolower($1) ~ /^[[:space:]]*flags[[:space:]]*$/ {print tolower($2); exit}')"
  fi

  [[ " $flags " == *" avx "* ]]
}

# MongoDB 5.0+ requires AVX on x86-64. ARM64 has separate microarchitecture
# requirements and must not be classified by this x86-specific check.
mongo_requires_no_avx_pin() {
  is_amd64_cpu && ! cpu_supports_avx
}

prepare_mongo_cpu_compatibility() {
  local compose_tag

  MONGO_NO_AVX_PIN_ACTIVE=false
  mongo_requires_no_avx_pin || return 0
  MONGO_NO_AVX_PIN_ACTIVE=true
  compose_tag=$(get_current_compose_tag mongo)

  echo -e "${YELLOW}⚠️ This x86-64 CPU does not expose AVX instructions. MongoDB 5.0+ cannot run on this host.${NC}"
  echo -e "${YELLOW}⚠️ MongoDB is pinned at ${MONGO_NO_AVX_VERSION}; newer MongoDB releases will not be offered.${NC}"
  echo -e "${BLUE}🔗 https://www.mongodb.com/docs/manual/administration/production-notes/#x86-64${NC}"

  case "$compose_tag" in
    latest|undetermined)
      replace_compose_tag mongo "$MONGO_NO_AVX_VERSION"
      echo -e "${BLUE}📌 Updated $COMPOSE_FILE to mongo:${MONGO_NO_AVX_VERSION} before starting MongoDB.${NC}"
      ;;
    4.4.*)
      ;;
    4.*)
      echo -e "${RED}❌ The configured MongoDB tag is '$compose_tag'. MongoDB must be upgraded through each supported release series before reaching ${MONGO_NO_AVX_VERSION}.${NC}" >&2
      echo -e "${RED}❌ Leaving the MongoDB tag unchanged; a direct automatic jump could make the database unusable.${NC}" >&2
      return 1
      ;;
    *)
      echo -e "${RED}❌ The configured MongoDB tag is '$compose_tag'. An automatic downgrade to ${MONGO_NO_AVX_VERSION} could make newer database files unusable.${NC}" >&2
      echo -e "${RED}❌ Leaving the MongoDB tag unchanged. Restore a compatible backup or move the installation to an AVX-capable CPU.${NC}" >&2
      return 1
      ;;
  esac
}

# Function to check system memory and if less than 16GB display a warning message about building locally
memory_check() {
  # Required memory in kB (15 GB = 16 * 1024 * 1024) - Slightly less than 16GB as it will likely report 15.xGB
  required_kb=$((15 * 1024 * 1024))

  # Read MemTotal from /proc/meminfo
  if [[ -r /proc/meminfo ]]; then
    mem_kb=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
  else
    echo -e "${YELLOW}⚠️ Unable to detect system memory. Native image builds need 16GB+ RAM.${NC}"
    return 1
  fi

  # Convert to GB for display
  mem_gb=$((mem_kb / 1024 / 1024))

  if (( mem_kb < required_kb )); then
    echo -e "⚠️ ${YELLOW}Warning: System has only ${mem_gb}GB of RAM. The Remote Falcon images may fail to build with less than 16GB of RAM!"
    return 1
  else
    #echo -e "✅ ${GREEN}Memory check passed:${NC} ${mem_gb} GB detected."
    return 0
  fi
}

# Function to select the lower-memory Dockerfile when native local builds are likely to fail
select_dockerfile_for_host() {
  local low_memory="${1:-}"

  DOCKERFILE="${DOCKERFILE:-Dockerfile.dev}"

  if [[ "$DOCKERFILE" != "Dockerfile" && "$DOCKERFILE" != "Dockerfile.dev" ]]; then
    echo -e "${YELLOW}⚠️ Invalid DOCKERFILE value '$DOCKERFILE'. Resetting to Dockerfile.dev.${NC}"
    DOCKERFILE="Dockerfile.dev"
  fi

  if [[ "$low_memory" != "true" && "$low_memory" != "false" ]]; then
    if memory_check; then
      low_memory=false
    else
      low_memory=true
    fi
  fi

  if ! github_workflow_builds_configured && [[ "$low_memory" == "true" ]]; then
    DOCKERFILE="Dockerfile.dev"
    echo -e "${YELLOW}⚠️ GitHub workflow builds are not configured and this system has less than 16GB RAM. Setting DOCKERFILE=Dockerfile.dev for lower-memory JVM image builds.${NC}"
  fi
}

# Function to update RF service dockerfile paths, except for ui which does not have a Dockerfile.dev variant and should always use Dockerfile regardless of memory constraints
update_compose_dockerfile_paths() {
  sed -i -E \
"s#(^[[:space:]]*dockerfile:[[:space:]]*)apps/(plugins-api|control-panel|viewer|external-api)/(Dockerfile|Dockerfile\.dev|\$\{DOCKERFILE\})#\1apps/\2/\${DOCKERFILE}#" "$COMPOSE_FILE"

  # Remove dockerfile line from ui service if present
  awk '
    /^[[:space:]]{2}ui:/ {
      in_ui=1
      print
      next
    }

    in_ui && /^[[:space:]]{2}[A-Za-z0-9_-]+:/ {
      in_ui=0
    }

    in_ui && /^[[:space:]]*dockerfile:[[:space:]]*/ {
      next
    }

    { print }
  ' "$COMPOSE_FILE" > "${COMPOSE_FILE}.tmp" \
    && mv "${COMPOSE_FILE}.tmp" "$COMPOSE_FILE"
}

ensure_quarkus_mongo_environment() {
  local service="$1" temporary mongo_uri
  case "$service" in plugins-api|viewer) ;; *) return 0 ;; esac
  mongo_uri=$(sed -n 's/^MONGO_URI=//p' "$ENV_FILE") || return 1
  if [[ "$mongo_uri" == \"*\" || "$mongo_uri" == \'*\' ]]; then
    mongo_uri="${mongo_uri:1:${#mongo_uri}-2}"
  fi
  temporary=$(mktemp "${COMPOSE_FILE}.XXXXXX") || return 1
  # Older installs only supplied MONGO_URI, which newer Quarkus images ignore.
  # Preserve explicit overrides and add the runtime setting only to this service.
  RF_MIGRATION_MONGO_URI="$mongo_uri" awk -v target="$service" '
    /^  [A-Za-z0-9_-]+:/ { service=$1; sub(/:$/, "", service) }
    NR==FNR {
      if (service==target && /QUARKUS_MONGODB_CONNECTION_STRING[=:]/) present=1
      next
    }
    { print }
    service==target && !present && /^      - MONGO_URI=/ {
      value=$0; sub(/^      - MONGO_URI=/, "", value)
      # Inline the original template so Compose expands nested credentials once.
      if (value=="${MONGO_URI}" && ENVIRON["RF_MIGRATION_MONGO_URI"]!="") value=ENVIRON["RF_MIGRATION_MONGO_URI"]
      print "      - QUARKUS_MONGODB_CONNECTION_STRING=" value
    }
  ' "$COMPOSE_FILE" "$COMPOSE_FILE" > "$temporary" &&
    cat "$temporary" > "$COMPOSE_FILE"
  local result=$?
  rm -f "$temporary"
  return "$result"
}

ensure_control_panel_environment() {
  local service="$1" temporary
  [[ "$service" == control-panel ]] || return 0
  temporary=$(mktemp "${COMPOSE_FILE}.XXXXXX") || return 1
  awk '
    /^  [A-Za-z0-9_-]+:/ { service=$1; sub(/:$/, "", service) }
    NR==FNR {
      if (service=="control-panel" && /^[[:space:]]+- DOMAIN=/) domain=1
      if (service=="control-panel" && /^[[:space:]]+- IMAGES_CDN_ENDPOINT=/) cdn=1
      next
    }
    service=="control-panel" && /^    environment:/ {
      print
      if (!domain) print "      - DOMAIN=${DOMAIN}"
      if (!cdn) print "      - IMAGES_CDN_ENDPOINT=https://${DOMAIN}/${IMAGES_S3_BUCKET}"
      next
    }
    service=="control-panel" && /^[[:space:]]+- IMAGES_CDN_ENDPOINT=[$][{]IMAGES_CDN_ENDPOINT[}]/ {
      print "      - IMAGES_CDN_ENDPOINT=https://${DOMAIN}/${IMAGES_S3_BUCKET}"
      next
    }
    { print }
  ' "$COMPOSE_FILE" "$COMPOSE_FILE" > "$temporary" &&
    cat "$temporary" > "$COMPOSE_FILE"
  local result=$?
  rm -f "$temporary"
  return "$result"
}

ensure_service_runtime_environment() {
  ensure_quarkus_mongo_environment "$1" && ensure_control_panel_environment "$1"
}

# Function to match compose service name with container name
get_container_name() {
  local service_name="$1"
  case "$service_name" in
    *)
      echo "$service_name"
      ;;
  esac
}

# Function to fetch current version directly from the container when it is running.
get_current_version() {
  local service_name=$1

  case "$service_name" in
    plugins-api|control-panel|viewer|ui|external-api)
      docker ps --filter "name=$(get_container_name "$service_name")" --format '{{.Image}}' | sed -E 's|^.*:||'
      ;;
    cloudflared)
      docker exec "$(get_container_name "$service_name")" cloudflared --version | sed -n 's/^cloudflared version \([0-9.]*\).*/\1/p'
      ;;
    nginx)
      docker exec "$(get_container_name "$service_name")" nginx -v 2>&1 | sed -n 's/^nginx version: nginx\///p'
      ;;
    mongo)
      docker exec "$(get_container_name "$service_name")" bash -c "mongod --version | grep -oP 'db version v\\K[\\d\\.]+'" | tr -d '[:space:]'
      ;;
    versitygw)
      docker exec "$(get_container_name "$service_name")" versitygw --version | awk '/^Version/ {print $3}'
      ;;
    *)
      echo -e "${RED}❌ Failed to get current version. Unsupported container: $service_name${NC}" >&2
      exit 1
      ;;
  esac
}

# Function to get the current compose tag
get_current_compose_tag() {
  local service_name="$1"
  local current_tag

  current_tag=$(grep -m1 -E "^[[:space:]]*image:.*${service_name}:" "$COMPOSE_FILE" | sed -E "s|.*${service_name}:([^\" ]+).*|\1|")

  if [[ -z "$current_tag" ]]; then
    echo "undetermined"
  else
    echo "$current_tag"
  fi
}

# Function to update a Remote Falcon service build context
update_rf_build_context() {
  local service_name="$1"
  local ref="$2"
  local context="${REMOTE_FALCON_PLATFORM_GIT_URL}#${ref}"
  local tmp_file="${COMPOSE_FILE}.tmp"

  if [[ "$service_name" == "ui" ]]; then
    context="${REMOTE_FALCON_PLATFORM_GIT_URL}#${ref}:${REMOTE_FALCON_APPS_DIR}/${service_name}"
  fi

  awk -v service="$service_name" -v context="$context" '
    $0 ~ "^[[:space:]][[:space:]]" service ":" {
      in_service = 1
      print
      next
    }

    in_service && $0 ~ "^[[:space:]][[:space:]][A-Za-z0-9_-]+:" {
      in_service = 0
    }

    in_service && $0 ~ "^[[:space:]]*context:[[:space:]]*" {
      match($0, /^[[:space:]]*/)
      indent = substr($0, RSTART, RLENGTH)

      print indent "context: " context
      in_service = 0
      next
    }

    { print }
  ' "$COMPOSE_FILE" > "$tmp_file" && mv "$tmp_file" "$COMPOSE_FILE"
}

# Function to replace the compose tag with version for a given service
replace_compose_tag() {
  local service_name="$1"
  local tag="$2"

  case "$service_name" in
    plugins-api|control-panel|viewer|ui|external-api)
      # If full commit is passed then update the build context line in compose.yaml to allow local builds from the correct commit
      if (( ${#tag} > 7 )); then
        update_rf_build_context "$service_name" "$tag"
      fi

      tag=${tag:0:7} # Ensures that we use short sha for image tag if full commit is passed
      sed -i -E "s|(^[[:space:]]*image:[[:space:]]*\"?)([^\"[:space:]]*${service_name}):[^\"[:space:]]+(\"?)|\1\2:${tag}\3|" "$COMPOSE_FILE"
      ;;
    cloudflared)
      sed -i.bak -E "s|cloudflare/cloudflared:[^[:space:]]+|cloudflare/cloudflared:$tag|" "$COMPOSE_FILE"
      ;;
    nginx)
      sed -i.bak -E "/^\s*image:\s*nginx:[^[:space:]]+/s|nginx:[^[:space:]]+|nginx:$tag|" "$COMPOSE_FILE"
      ;;
    mongo)
      sed -i.bak -E "/^\s*image:\s*mongo:[^[:space:]]+/s|mongo:[^[:space:]]+|mongo:$tag|" "$COMPOSE_FILE"
      ;;
    versitygw)
      sed -i.bak -E "s|versity/versitygw:[^[:space:]]+|versity/versitygw:$tag|" "$COMPOSE_FILE"
      ;;
    *)
      echo -e "${RED}❌ Failed to replace compose tags. Unsupported container: $service_name${NC}" >&2
      exit 1
      ;;
  esac
}

# Check the version is in the valid version format and not set to 'latest' or other invalid formats
check_tag_format() {
  local service_name="$1"
  local tag="$2"
  local format_regex
  #local format

  case "$service_name" in
    plugins-api|control-panel|viewer|ui|external-api)
      format_regex="^[0-9a-f]{7}$"
      #format="abcd123"
      ;;
    cloudflared)
      format_regex="^[0-9]{4}\.[0-9]{1,2}\.[0-9]+$"
      #format="XXXX.XX.X"
      ;;
    nginx)
      format_regex="^[0-9]{1,2}\.[0-9]{1,2}\.[0-9]{1,2}$"
      #format="XX.XX.XX"
      ;;
    mongo)
      format_regex="^[0-9]{1,2}\.[0-9]+\.[0-9]{1,2}$" 
      #format="XX.X.XX"
      ;;
    versitygw)
      format_regex="^v?[0-9]+\.[0-9]+\.[0-9]+$"
      #format="vX.X.X"
      ;;
    *)
      echo -e "${RED}❌ Failed to check version format. Unsupported container: $service_name${NC}" >&2
      exit 1
      ;;
  esac

  if [[ $tag =~ $format_regex ]]; then
    # Return valid format
    return 0
  else
    # Return invalid format
    # echo -e "${YELLOW}⚠️ $service_name current version $tag is not in the valid format ($format).${NC}"
    return 1
  fi
}

is_container_running() {
  local service_name="$1"

  rf_compose ps --services --filter "status=running" | grep -q "^${service_name}$"
}

get_container_network() {
  docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{println $k}}{{end}}' "$1" | head -n1
}

# Function to check if the bucket policy for the images bucket is set correctly by using the aws-cli container on the same Docker network to query the S3 API for the bucket policy and then using jq to validate that the correct policy statements are present
check_bucket_policy() {
  local container_name="$1"

  policy_json=$(docker run --rm --network "container:$container_name" -e AWS_ACCESS_KEY_ID="$S3_ROOT_USER" -e AWS_SECRET_ACCESS_KEY="$S3_ROOT_PASSWORD" amazon/aws-cli --endpoint-url http://$container_name:7070 s3api get-bucket-policy --bucket "$IMAGES_S3_BUCKET" 2>/dev/null)

  rc=$?

  # No policy exists
  if [[ $rc -ne 0 ]]; then
    return 1
  fi

  # Extract inner JSON string
  policy=$(echo "$policy_json" | jq -r '.Policy | fromjson')

  # Validate required pieces
  echo "$policy" | jq -e \
    --arg bucket "$IMAGES_S3_BUCKET" \
    --arg key "$S3_ACCESS_KEY" '
      (
        .Statement[] |
        select(.Sid=="PublicRead") |
        select(.Effect=="Allow") |
        select(.Principal=="*") |
        select(.Action[]=="s3:GetObject") |
        select(.Resource[]=="arn:aws:s3:::\($bucket)/*")
      )
      and
      (
        .Statement[] |
        select(.Sid=="AppAccessUserOnly") |
        select(.Principal.AWS==$key)
      )
    ' >/dev/null 2>&1
}

versitygw_init() {
  # The credentials can already be customized while the selected data path is
  # empty. The initializer is idempotent, so always ensure the user, bucket,
  # and public policy exist after containers are deployed.
  if [ -f "$SCRIPT_DIR/versitygw_init.sh" ]; then
    bash "$SCRIPT_DIR/versitygw_init.sh"
  else
    echo -e "${RED}❌ versitygw_init.sh script not found.${NC}" >&2
    return 1
  fi
}

mongo_init() {
  if [ -f "$SCRIPT_DIR/mongo_init.sh" ]; then
    bash "$SCRIPT_DIR/mongo_init.sh"
  else
    echo -e "${RED}❌ mongo_init.sh script not found.${NC}" >&2
    return 1
  fi
}

# ========== END Shared Functions ==========

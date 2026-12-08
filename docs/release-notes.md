# Release Notes

## 2026.12.8.2

- Running the installer over an existing installation now preserves its Compose image tags and pinned Remote Falcon build revision.
- The PostHog relay rebuild stops if UI or Nginx is unpinned. The update guide explains how to recover the previous pins from a backup if Compose was reset to `latest`.

## 2026.12.8.1

- Configure a PostHog project token and US or EU ingestion host to send viewer analytics through your own Remote Falcon domain. The setup script rebuilds the UI for the relay, and Nginx forwards the visitor IP supplied by Cloudflare Tunnel.
- Existing installations with PostHog configured can approve a targeted UI rebuild from `configure-rf.sh`. It offers the rebuild again if the running UI is still on the previous image. Use `--rebuild-ui` to select it directly. The rebuild restarts UI and Nginx.
- Script updates keep pinned Remote Falcon build revisions so rebuilding the UI for PostHog stays aligned with the installed release.

## 2026.12.4.1

- Health checks now load the Remote Falcon `.env` explicitly when checking which containers are running, including when launched from another directory.
- Container updates fix existing `.env` files that list MongoDB credentials below the connection URL. The updater backs up the file and keeps the existing credential values. MongoDB setup also puts newly added credentials before the URL so Compose can read them without warnings.

## 2026.11.16.3

- Release validation is now independent of the installation host's available memory, so the `2026.11.16.2` memory preflight can be installed on a ballooned low-memory VM.

- The bootstrap installer now stops immediately when release validation or script installation fails. It no longer continues into the installation's older upgrader, which could bypass the new memory preflight and enter the legacy local-backend build rollback path.

## 2026.11.16.2

- Public-image migrations and coordinated public updates now stop before changing configuration, disabling private image-builder workflows, pulling images, or recreating containers unless Linux can see at least 3584 MiB of memory. Direct UI rebuilds use the same preflight. The error explains that a VM configured with 4 GiB may still need its ballooning minimum raised before retrying.

- Public-image migration now has one interrupt-safe rollback owner. A failed or cancelled pull/build restores the private `.env`, Compose configuration, and workflows without touching the still-running application containers. If recreation had begun, rollback uses `--no-build`, preventing `${REPO}` from expanding to `ghcr.io/username/repo/` and triggering unintended local builds.

## 2026.11.16

- Legacy AMD64 and ARM64 upgrades now offer to migrate an existing private image-builder installation to the coordinated public backend images. Accepting disables active `build.yml`, `build-all.yml`, and `build-container.yml` GitHub Actions workflows, removes the `REPO` and `GITHUB_PAT` compatibility override, pulls the four public backends, and continues to build the deployment-specific UI locally at the same platform commit.

- The migration remains available on later upgrades even when the earlier platform-tag transition has already completed. Non-interactive upgrades retain the private builder unless `RF_MIGRATE_PUBLIC_IMAGES=true` is set explicitly. A failed migration restores the previous `.env`, Compose configuration, application containers, and any workflows that the installer disabled.

## 2026.11.5

- Added an SSH-friendly configuration wizard with a plain-terminal fallback, masked secret entry, clearer Cloudflare and manual-certificate guidance, direct documentation links, and an explicit final review that shows only the changes and actions that will be applied.

- Added safer preview and automation options with `--plan`/`--dry-run`, `--validate-only`, separate non-interactive input and approval controls, atomic `.env` updates, and explicit JWT rotation. No packages, files, external resources, builds, or containers are changed until the reviewed plan is approved.

- Updated public application deployments to pull all four coordinated backend images, build the deployment-specific UI from the same upstream commit, and restart all five Remote Falcon application services as one health-checked rollback boundary. Self-hosted UI links now use the installation's configured domain, port, subdomain, and `SWAP_CP` routing.

- Improved container updates with accurate pull/build reporting, concrete version resolution for `latest` infrastructure images, targeted service health checks, and actionable detection of full `/tmp` filesystems, including deleted files that are still held open.

- Corrected fresh-install sequencing so application containers are checked before public routing is available, VersityGW credentials and storage are initialized once after the complete stack starts, and Control Panel is not started prematurely. Failed initial deployments remain available for diagnosis instead of attempting to restore a deployment that did not previously exist.

- Updated the installation and script documentation for the new workflow and removed the deprecated GitHub image-builder configuration page from the latest documentation while retaining it in historical versions.

## 2026.10.5

- MongoDB now receives a random root password when the shipped default is detected. Existing databases are updated through MongoDB instead of only changing `.env`, and interrupted rotations retain a private recovery marker.

- Remote Falcon application containers now use a dedicated `remotefalcon` MongoDB user with a random password and `readWrite` access limited to the `remote-falcon` database. Custom MongoDB root credentials and existing data paths are preserved.

- MongoDB health, administrator, and JWT helper queries now use the configured credentials instead of the former hard-coded `root:root` login.

- Script updates now display the installed and available release versions. Matching versions leave files unchanged unless `./update_scripts.sh --force` is used to deliberately restore the release's managed files.

- Fixed installed updaters replacing `install.sh` while that same file was still being read, which could leave the successful update followed by a malformed command such as `ET_DIR && pwd): command not found`.

## 2026.9.29.4

### Public multi-platform backend images

- Added coordinated public `linux/amd64` and `linux/arm64` images for plugins-api, control-panel, viewer, and external-api. End users can pull these images anonymously without a GitHub account, Personal Access Token, or private image-builder repository; the deployment-specific UI continues to build locally.

- Public images build on native Ubuntu 24.04 runners and publish one multi-platform manifest per Remote Falcon platform commit. Scheduled runs skip commits that already have all four complete manifests, while manual runs rebuild them using the GitHub Actions layer cache.

- Added native runtime smoke tests for every service and architecture. Each architecture image must pull with the expected CPU architecture and remain running against MongoDB before coordinated commit, date, and `latest` tags are promoted.

- Updates now verify all four immutable public backend images before changing an installation and consistently use the platform commit SHA instead of older per-application SHAs. Existing private image-builder settings remain available as a compatibility override.

### Installation and update compatibility

- Fresh installations and existing `.env` files now receive the public-image repository and tag-mode settings, eliminating missing-variable warnings. Secret prompts display masked `*` characters as values are typed or pasted.

- On x86-64 CPUs without AVX, fresh MongoDB configurations are pinned to `4.4.29`. Container updates explain the compatibility pin and do not offer MongoDB 5.0 or newer on those systems.

- NGINX, Cloudflared, MongoDB, and Versity Gateway initially resolve from `latest`, then the configuration pass rewrites Compose with each detected concrete version. Existing installations continue to preserve their current image references during script updates.

- The legacy upgrade installer can locate an existing Remote Falcon installation automatically, supports an explicit `--target` override, installs `jq` through a supported package manager when necessary, and verifies OpenSSL and Docker Compose before changing installation files.

- Health checks now diagnose Control Panel `403` responses caused by a Versity Gateway access key mismatch and provide the required recovery steps.

### Documentation and automation

- Removed the obsolete GitHub setup step and outdated GIFs from current installation guidance, stopped public-image configuration from installing GitHub CLI, and marked private image-builder instructions as deprecated compatibility documentation.

- Documentation is now published from tagged releases with a version selector. A manual workflow preserves the final private-builder-era documentation for older installations.

- Fixed strict documentation builds by checking out complete Git history, preventing the revision-date plugin's shallow-clone warning from failing the workflow.

- Pinned all GitHub-hosted workflow runners to Ubuntu 24.04 and upgraded Checkout, Setup Python, and Cache to immutable Node.js 24 action releases.

## 2026.9.27.6

- Fixed the release self-test failure that occurred after accepting Docker group enrollment. The post-upgrade `newgrp docker` prompt no longer depends on optional terminal color variables, including in the isolated legacy-upgrade test environment.

## 2026.9.27.5

- Fixed legacy Versity Gateway upgrades using different storage paths before and after migration. Trailing whitespace is removed from preserved `.env` values, the default `VERSITYGW_PATH` no longer contains a trailing space, and all initializer Compose operations now use the same explicit `.env` handling as the final deployment.

- Health checks now use private per-run temporary files, preventing a prior privileged upgrade from leaving root-owned `/tmp` files that break later checks. When the installer adds Docker group membership, it now prompts the user to run `newgrp docker` in the original SSH session after the upgrade.

## 2026.9.27.4

- Legacy MinIO migration no longer requires the retired `remote-falcon-images.minio` container to exist. When `/home/minio-volume` remains, the initializer starts a temporary `coollabsio/minio:latest` server with the preserved credentials and volume, mirrors and verifies every object, removes the temporary container, and retains the original data at a dated `.migrated-*` path. A failed migration leaves the source path in place.

## 2026.9.27.3

- Prevented terminal-control warnings while monitoring image-builder workflows from non-interactive upgrade sessions such as SSH. Build progress remains visible without requiring a configured `TERM` value.

## 2026.9.27.2

- Legacy upgrades now install or update the unified `build.yml` workflow in an existing GitHub image-builder repository, synchronize the complete current build-secret set, and force all five Remote Falcon application images through one coordinated matrix build. The running application stack is changed only after every image builds successfully.

- Strengthened Versity Gateway initialization during upgrades. Bucket and owner creation failures now stop the upgrade, the created bucket and public policy are verified before migration continues, and the final health check no longer attempts to list objects from a missing bucket.

## 2026.9.27.1

- Older installations now detect missing Docker access before the upgrade changes any files. Interactive upgrades offer to add the current user to the Docker group, warn that this grants root-level host privileges, and continue immediately as the same user after administrator authentication without requiring a logout or creating root-owned installation files.

## 2026.9.26.1

- Added a one-command upgrade path for older installations. The installer now merges and validates configuration, updates containers with rollback checks, migrates legacy MinIO storage, removes retired containers, and runs the final full-stack health check automatically.

## 2026.9.25.1

- Added targeted health checks such as `./health_check.sh 0s plugins-api` while retaining all services as the default. Container upgrades now launch one targeted health-check process and let that process handle endpoint retries within the deployment deadline.

- Added upgrade-time compatibility migrations for older Compose files. Plugins-api and viewer receive the Quarkus MongoDB connection setting, while control-panel receives `DOMAIN` and a fully expanded image CDN URL.

- Restored automatic `.env`, `compose.yaml`, and `default.conf` updates for existing installations. Existing environment values, custom environment keys, and all service image references are retained while the current configuration structure is applied.

- Added pre-apply Docker Compose validation and rollback coverage. Older CPU-compatible MongoDB pins remain unchanged, and previous configuration files are retained in the dated script-update backup.

- Split release-payload regression checks from repository publication checks so the exact compact archive downloaded by existing installations can validate itself without requiring documentation or CI-only files.

- Fixed Remote Falcon image update prompts so they display the correct short commit tag.

## 2026.9.19.4

- GitHub releases now use the matching section from the documentation release notes as their release description, so the Releases page shows the same detailed change summary as the documentation site.

- Release publication now fails when the version does not have a matching, nonempty documentation release notes section.

## 2026.9.19.3

- Removed the obsolete `minio_init.sh` now that object storage uses Versity Gateway. The MinIO migration path remains in `versitygw_init.sh` for installations that still have legacy data.

- Removed the legacy interactive `revert.sh`. Script updates already preserve live configuration, stage new templates for review, back up managed scripts, and automatically restore scripts after a failed update.

- The release updater now removes both retired scripts from existing installations while retaining copies in the versioned script backup directory.

- Made legacy MinIO migration automatic and safer for installations using `/home/minio-volume`. The migration can start the known stopped Remote Falcon MinIO container, verifies migrated object paths and sizes, stops the retired container, and preserves the source volume as a dated backup instead of deleting it.

- Pinned NGINX, Cloudflared, MongoDB, and Versity Gateway to tested version tags so a container recreation cannot silently introduce a new infrastructure version. The guarded container updater remains the supported upgrade path.

- Added ShellCheck, actionlint, and Docker Compose validation to CI. GitHub Actions now use immutable commit references and documentation dependencies use exact versions.

- Added `install-manifest.txt` as the shared source of truth for release contents, installed executables, configuration templates, and retired files.

## 2026.9.19.2

- Added `tests/fresh-deployment-test.sh` for repeatable Debian VM validation of release upgrades, fresh local image builds, and fresh GitHub image builder deployments. The harness reuses an existing private `.env`, assigns isolated data paths, requires explicit authorization before replacing fixed-name test containers, and records per-mode logs and results.

- Versity Gateway initialization now runs idempotently after deployment even when copied credentials are already nondefault, which ensures a fresh data directory receives its user, bucket, and public read policy.

- Health checks now fail when Versity Gateway is not ready or when its configured bucket, owner, or public policy is missing.

- Reduced the downloadable release archive to installer and updater runtime files. Documentation remains in the repository and is published to the documentation site, while the approximately 19 MB documentation image directory is no longer duplicated in every installation archive.

## 2026.9.19.1

- Added checksummed public release installation and self updates that work without a GitHub account. Updates preserve the active `.env`, `compose.yaml`, and `default.conf`, stage new templates for review, and back up installed scripts.

- Updated fresh local and remote installations for the current Remote Falcon platform monorepo and platform commit image tags.

- Fixed runtime MongoDB configuration for Quarkus and Spring services so Docker Compose expands credentials correctly instead of passing nested variable expressions into containers.

- Remote workflow deployments now start required dependencies and validate the newly built services before the complete stack health check.

- Container updates validate the service being replaced, propagate failures to `configure-rf.sh`, and prevent unattended MongoDB major version upgrades.

- Verified fresh local builds and all five GitHub image builder jobs on Debian, followed by complete live endpoint, certificate, NGINX, MongoDB, and Versity Gateway checks.

## 2026.5.29.1

- Feature: added unified CI workflow that supports scheduled matrix builds and workflow_dispatch with per-service inputs and per-service SHA override (build-all, build single, or build-all with explicit SHAs). File: build.yml.

- Updated configure-rf.sh workflow update checks to include the new unified build.yml workflow when checking, copying, and committing image builder workflow updates.

- Updated run_workflow.sh to trigger the unified build.yml workflow instead of switching between build-all.yml and build-container.yml.

- Fixed run_workflow.sh so explicit service commit builds update compose.yaml image tags before pulling images, ensuring commands such as `./run_workflow.sh external-api=6a96bdf ui=f781ef4 control-panel=1537f5e plugins-api=40c5cdf viewer=d451653` pull the newly built tags.

- Updated health_check.sh to display an informational message when the configured S3 image bucket exists but contains no objects, instead of leaving the object information section blank.

## 2026.5.20.2

- Fixed compose.yaml to move MONGO_URI to environment variables for plugins-api and viewer.

- Updated shared_functions.sh Mongo DB function to check for remotefalcon DB an skip if it does not exist.

- Fixed some syntax in update_containers.sh.

## 2026.5.20.1

- Fixed initial downloads for compose.yaml, .env, and default.conf so they are pulled from the remotefalcon directory and fail on HTTP errors instead of saving a 404 response as a local file.

- Updated configure-rf.sh low-memory build handling to offer an explicit image build strategy choice: local Dockerfile.dev builds, GitHub workflow builds, or forced local Dockerfile builds.

- configure-rf.sh now skips the manual origin certificate/key prompt when setup_cloudflare.sh already configured the certificate and key during automatic Cloudflare setup.

- Various other fixes.

## 2026.5.19.1

- compose.yaml now uses `${DOCKERFILE}` for Remote Falcon app builds, including `dockerfile: apps/<service>/${DOCKERFILE}` for backend services and `dockerfile: ${DOCKERFILE}` for ui.

- configure-rf.sh now skips the GitHub workflow setup prompt on ARM CPUs because free GitHub-hosted runners are not feasible for building ARM images.

- configure-rf.sh now selects `DOCKERFILE=Dockerfile.dev` when native local image builds are likely to fail due to low memory and GitHub workflow builds are not configured.

## 2026.5.15.1

- Fixed local Remote Falcon builds from the monorepo by using the correct build context for each app type.

- plugins-api, control-panel, viewer, and external-api now build from the monorepo root context with `dockerfile: apps/<service>/Dockerfile`, which preserves access to shared monorepo files referenced by their Dockerfiles.

- ui now builds from `remote-falcon-platform.git#<ref>:apps/ui` without a `dockerfile:` override because its Dockerfile expects `package.json`, `package-lock.json`, and `.npmrc` at the build context root.

- Updated shared_functions.sh so pinned SHA updates preserve the correct context/dockerfile layout per service and remove stale `dockerfile:` lines when switching ui back to its app-directory context.

- Updated configure-rf.sh compose update handling so existing installs keep their pinned Remote Falcon refs while migrating old per-repo or monorepo app-context lines into the correct current compose format.

- Tightened Remote Falcon image tag validation to require an exact 7-character commit tag.

## 2026.5.14.1

- Updated Remote Falcon app build contexts for the new [remote-falcon-platform](https://github.com/Remote-Falcon/remote-falcon-platform) monorepo layout.

- compose.yaml now builds control-panel, external-api, viewer, and plugins-api from the Remote Falcon monorepo root context `https://github.com/Remote-Falcon/remote-falcon-platform.git#main` with `dockerfile: apps/<service>/Dockerfile`. The ui service uses `https://github.com/Remote-Falcon/remote-falcon-platform.git#main:apps/ui` because its Dockerfile copies npm files from the context root.

- Updated update_containers.sh to check the latest commit for each app path under `apps/<service>` instead of the retired individual Remote Falcon repositories.

- Updated shared_functions.sh, run_workflow.sh, and configure-rf.sh so pinned SHA builds and restored compose contexts use the correct monorepo context format for each service.

- Updated run_workflow.sh to allow for longer Remote Falcon monorepo builds by changing the workflow wait guidance from 15 minutes to 20 minutes.

- Updated documentation links and examples for the Remote Falcon app directories in the monorepo.

- Updated [Remote Falcon Image Builder template repository](https://github.com/Ne0n09/remote-falcon-image-builder) to use app-specific Remote Falcon commits for image tags.

- Update the [build-all](https://github.com/Ne0n09/remote-falcon-image-builder/blob/main/.github/workflows/build-all.yml) and [build-container](https://github.com/Ne0n09/remote-falcon-image-builder/blob/main/.github/workflows/build-container.yml) workflows to build from the [remote-falcon-platform](https://github.com/Remote-Falcon/remote-falcon-platform) monorepo and derive image tags from the latest commit touching each selected app under apps/<service>.

- This prevents scheduled builds from treating every service as changed when only the monorepo HEAD changes, allowing GHCR image existence checks to skip unchanged app images.

- Also update workflow build context/dockerfile resolution for monorepo app paths and refresh the README wording around private image builds and Remote Falcon documentation links.

## 2026.5.4.1

- Updated versitygw_init.sh so the bucket policy is built after default S3 credentials are replaced, preventing an invalid policy principal when reusing an existing Versity Gateway data directory.

- Fixed credential change tracking so Versity Gateway and control-panel containers restart when generated root or S3 credentials change.

- Added safer quoting around Versity Gateway admin and MinIO migration commands.

- Cleaned up Versity Gateway initialization messages and removed unused MinIO migration fallback code.

## 2026.5.3.2

- A few fixes to the versitygw_init.sh and health_check.sh scripts.

- The MinIO migration will now check the running MinIO container to migrate to Versity Gateway.

- To kick off the migration to Versity Gateway from MinIO you must run ./configure-rf.sh and check for container updates.

## 2026.5.3.1

- MinIO has been replaced with [Versity Gateway](https://www.versity.com/products/versitygw/)!

- MinIO is pretty much dead and hasn't been receiving any updates in quite some time.

- There is a new helper script versitygw_init.sh that will configure Versity Gateway and migrate any existing MinIO data to the new S3 bucket on Versity Gateway.

- The following files have been updated for this change: .env, compose.yaml, default.conf, configure-rf.sh, health_check.sh, shared_functions.sh, and update_containers.sh.

## 2026.4.26.1

- Multiple updates to .env, compose.yaml, default.conf, sync_repo_secrets.sh to allow the Image Hosting page to display the correct Image URL. This adds IMAGES_S3_BUCKET and IMAGES_CDN_ENDPOINT to the .env and compose.yaml.

- Updated remote-falcon-image-builder workflows to use new actions versions and to add caching.

- Small update to health_check.sh to reference https://controlpanel.yourdomain.com/signup if no shows exist in MongoDB.

## 2026.3.30.1

- Updated remote-falcon-image-builder workflows to use new actions versions due to node20 deprecation.

- Fixed configure-rf.sh missing get_input for the image builder workflow update prompt.

## 2025.11.30.1

- Updated configure-rf.sh to add a warning for FPP 9 to update Apache CSP and to also link to post-install docs.

- Updated post-install and updates documentation.

## 2025.11.20.1

- Updated run_workflow.sh and configure-rf.sh to fix images not being pulled from GHCR if rebuilding at current version.

- run_workflow.sh will now just do 'sudo docker compose -f "$COMPOSE_FILE" pull' and 'sudo docker compose -f "$COMPOSE_FILE" up -d --force-recreate' to ensure any ARG changes are applied.

## 2025.11.9.1

- Updated configure-rf.sh to ask for Cloudflare API token for automatic Cloudflare installation

- Removed CLARITY_PROJECT_ID arg from compose.yaml and configure-rf.sh.

- Updated setup_cloudflare.sh to support passing the Cloudflare API token via arg either interactively or non-interactively.

- This allows for even simpler automatic installation:

    ```sh
    ./configure-rf.sh -y --no-updates \
    --set DOMAIN=<yourdomain.com> \
    --set CF_API_TOKEN=<your_Cloudflare_API_token> \
    --set GITHUB_PAT=<GitHub_PAT_for_image_builder>
    ```

- Updated setup_cloudflare.sh to fix a typo in the cloudflared container check.

- Updated shared_function.sh to properly tag coollabs/minio images when replace_compose_tag is called.

- Other misc configure-rf.sh fixes.

## 2025.11.8.1

- Many updates to configure-rf.sh to support running it non-interactively to automate deployment:

    ```sh
    ./configure-rf.sh [-y|--non-interactive] [--update-all|--update-scripts|--update-files|--update-workflows|--no-updates] [--set KEY=VALUE ...]
    ```

- Updated setup_cloudflare.sh to add flags to run the script automatically:

    ```sh
    ./setup_cloudflare.sh [-y|--non-interactive] [--domain <domain.com>] [--api-token <api-token>]
    ```

- Example of combining both to spin up a basic installation automatically that uses GitHub for image building:

    ```sh
    ./setup_cloudflare.sh -y --domain <yourdomain.com> --api-token <your_Cloudflare_API_token> && ./configure-rf.sh -y --no-updates --set GITHUB_PAT=<GitHub_PAT_for_image_builder>
    ```

- Updated compose.yaml to use coollabsio/minio image since MinIO is no longer providing builds and added health check.

- Updated compose.yaml to change the environmental variables for control-panel and external-api.

- Updated update_containers.sh to use coollabsio/minio for MinIO updates.

- Updated share_functions.sh to remove yellow coloring from the existing .env variable display.

- Udpated minio_init.sh to check if the container is ready via host curl instead of docker exec curl.

- Other misc changes.

## 2025.10.24.1

- Updated configure-rf to force image build for all images if GH REPO set and all images are still tagged to latest in compoes.yaml.

- Updated run_workflow to only pull images for individual containers instead of all containers.

- Updated setup_cloudflare to auto download .env in order to populate the DOMAIN and TUNNEL_TOKEN for initial installs where configure-rf has not yet been run

- Updated update_containers to pin MinIO to release RELEASE.2025-09-07T16-13-09Z as the latest release since MinIO no longer producing images:
https://github.com/minio/minio/issues/21647#issuecomment-3418675115

## 2025.10.22.1

- Easier updates! When running configure-rf.sh it will display current local versions of [scripts](about/scripts.md), [files](about/files.md), and workflow versions and compare them to the latest available versions on GitHub.

- Updated configure-rf.sh to prompt for [compose.yaml, .env, and default.conf updates](updates.md#updating-scripts-and-configuration-templates) to assist with downloading new config file updates.

- Updated configure-rf.sh to prompt for [Remote Falcon Image Builder workflow updates](about/workflows.md#deprecated-private-buildyml).

- Removed ghcr.io/${REPO}/ from the default compose.yaml. This will automatically get updated by update_compose_image_path in shared_function.sh when update_container.sh or configure-rf.sh is run.

## 2025.10.19.1

- Added [setup_cloudflare.sh](install/cloudflare.md#automatic-configuration) to assist with automatic Cloudflare domain, certificate, SSL/TLS, tunnel, and DNS settings for initial or existing installations.

- Updated health_check.sh to include check for plugins-api and viewer not connecting to mongo.

- Updated health_check.sh to include 000 error code if DNS records are missing.

- Updated health_check.sh NGINX health check so if on-disk cert/key is changed NGINX will be restarted if it is running.

- Updated configure-rf.sh to display a prompt for [script updates](updates.md#updating-scripts-and-configuration-templates) to assist in downloading new script updates.

## 2025.10.14.1

- Moved MONGO_URI back as a build arg for plugins-api and viewer.

## 2025.10.13.1

- Added configuration question for Microsoft Clarity to configure-rf.sh.

- Updated .env to add CLARITY_PROJECT_ID.

- Updated compose.yaml to add CLARITY_PROJECT_ID.

- Updated sync_repo_secrets.sh to add CLARITY_PROJECT_ID.

- Added CLARITY_PROJECT_ID to build-all.yml and build-container.yml in the remote-falcon-image-builder template repo.

- Removed MONGO_URI as build arg for plugins-api and viewer and set it as env var.

## 2025.09.8.1

- **GitHub Actions integration!** This will allow you to easily configure a GitHub repo to build images via GitHub Actions workflows.

- The configure-rf and update_containers scripts have been completely overhauled to add this along with other improvements.

- Removed the update_rf_containers script as it is all integrated into the update_containers script.

- Added sync_repo_secrets and run_workflow scripts to facilitate building images on GitHub.

- Created a [template repository](https://github.com/Ne0n09/remote-falcon-image-builder) with the workflows that the configure-rf script will use to create a new private repo to run the GitHub Actions workflows.

- If a REPO is configured in the .env the configure-rf, update_containers, or run_workflow scripts will automatically add ```ghcr.io/${REPO}``` to the image path in compose.yaml.

- If a REPO is not configured it will also automatically remove it from the image path.

- Updated FPP 9 plugin configuration [steps](post-install.md#fpp-9-and-above-update-the-fpp-plugin-settings).

- Additional health checks in the health_check script.

- Various other changes

## 2025.06.16.1

- Updated configure-rf .env file version would not display if .env didn't already exist.

- Added FPP 9 configuration steps [here](post-install.md#fpp-9-and-above-update-the-fpp-plugin-settings).

- Updated update_rf_containers again to fix the current_ctx not being found properly.

## 2025.06.9.1

- Updated health_check errors and formatting. Added retry for RF container checks.

- Updated shared_functions to add MongoDB version during backup.

- Fixed update_rf_containers not displaying current image tag.

## 2025.06.6.1

- Updated health_check errors and formatting for RF container checks.

- Updated configure-rf list_file_versions placement in script.

- Updated update_containers formatting.

- Updated make_admin to allow selecting by number and updated formatting and coloring.

- Updated generate_jwt to allow selecting by number and updated formatting and coloring.

- Added revert script to assist with reverting back to previous compose.yaml, .env, or MongoDB backups.

## 2025.06.2.1

- Fixed some coloring on output in health_check.sh and configure-rf.

- Moved mongo_backup function to shared_functions.sh.

- configure-rf.sh now displays existing script versions to help keep track of updates.

## 2025.05.31.1

- configure-rf - Moved shared_functions.sh to source it earlier to ensure coloring takes effect.

- configure-rf - Moved service running check to only run if env update is accepted

- minio_init - Fixed parse_env_file "$ENV_FILE" to parse_env "$ENV_FILE" as this was causing duplicate variables.

- update_containers - Update image tag if container version is on latest and the compose version is not in a valid version tag format(such as 'latest'). This will allow for rolling back to backed up compose file.

## 2025.05.27.1

- Revamped pretty much everything! The configure-rf, update_containers, and update_rf_containers scripts have been updated to add colorization and simplification.

- Image checking in the update_rf_containers script has been updated.

- Updated various things to include MinIO for object storage! This allows you to use the 'Image Hosting' tab in the Control Panel to locally store viewer page images.

- Added minio_init script to assist in configuring the minio container for pretty much a hands off setup of MinIO.

- Updated compose.yaml to include minio container.

- Updated default.conf to add /remote-falcon-images path to point to minio container.

- Updated update_containers.sh to check for minio container updates.

- Added various variables to the .env file and moved some things in the compose.yaml to the .env file.

- Updated health_check script to display MinIO server local LAN link, server status, and bucket object info.

- Various other changes.

## 2025.05.12.1

- Updated update_containers.sh

- Removed the prompt to backup and just automatically backup Mongo.

- Updated sed command in prompt_to_update().

- Extract Mongo DB name, username, and password from MONGO_URI in the .env file.

- Removed health_check from update_containers.sh to simplify the script.

## 2025.3.30.1

- Fixed the update_rf_containers script. The build context for a container would incorrectly be updated to the context of the repo of another container.
- Fixed the wrong repo being displayed on the update prompt.

## 2025.3.6.1

- Updated update_rf_containers script to set the context to the GitHub commit hash in compose.yaml when updating to new image tag:

```yaml title="compose.yaml" linenums="1" hl_lines="3"
control-panel:
    build:
      context: https://github.com/Remote-Falcon/remote-falcon-platform.git#f12f5fbfa90c6f2358a2843ec340de771a7e88bf
      dockerfile: apps/control-panel/Dockerfile
      args:
        - OTEL_OPTS=
    image: control-panel:f12f5fb
    container_name: control-panel
```

- Updated update_rf_containers script to update the VERSION variable to YYYY.MM.DD version format when RF images are built and deployed.

- Updated compose.yaml to change jwt.user to use new ${USER_JWT_KEY} .env variable.
- Added USER_JWT_KEY to .env file.

- Updated configure-rf script to generate random JWT keys without asking for a value.

- Fixed configure-rf script to allow = in variable.

- Fixed configure-rf script to display variables that are not assigned.

- Updated some formatting on the update_containers script.

- Added MIXPANEL_KEY to compose.yaml and .env.

- Added MONGO_URI, OTEL_URI, OTEL_OPTS to .env.

- Added S3_ENDPOINT, S3_ACCESS_KEY, S3_SECRET_KEY to .env and compose.yaml.

- Updated compose.yaml viewer section to add MONGO_URI and OTEL_URI build args.

- Updated health_check script viewer endpoint to https://$DOMAIN/remote-falcon-viewer/q/health

## 2025.1.4.1

- Everything with regards to the compose.yaml files and configuration script has been updated. The two compose.yaml scripts for published and non-published ports have been removed to just the single compose.yaml with plugins-api port 8083 published. This is exactly how I have run RF for the 2024 season without any issues.

- Updated the configure-rf script to run outside of the 'remotefalcon' directory. It will also auto create the 'remotefalcon' directory if it is not found in the current directory.

- Added two update scripts. These scripts will display a list of changes in newer versions compared to your current container version and ask you to update. The scripts will directly modify your compose.yaml to update the image tag to the new version versus tagging the containers to 'latest'

- The update_containers.sh script can be run directly with:

!!! example "Update containers syntax"

    ```sh
      ./update_containers.sh [all|mongo|minio|nginx|cloudflared] [dry-run|auto-apply|interactive] [health]
    ```

!!! example "Update specific container"

    ```
      ./update_containers.sh cloudflared auto-apply health
      ⚙️ Checking for non-RF container updates...
      ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
      🔄 Container: cloudflared
      🔸 Current version: 2025.5.0
      🔹 Latest version: 2025.5.0
      ✅ cloudflared is up-to-date.
      🚀 Done. Non-RF container update process complete.
    ```

- Added health check script that gets called from the configure-rf.sh script and the update scripts.

- The health_check.sh script can be run directly with:

    `#!sh ./health_check.sh`

- The health check will check/display the following:

  - sudo docker ps -a

  - Remote Falcon endpoints

  - SSL certificate and private key match validation

  - Nginx configuration

  - Any shows configured on Remote Falcon in the format of the show URL.

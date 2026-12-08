<!-- VERSION=2026.12.8.2 -->

## Updating Remote Falcon images

Run the [update_containers](about/scripts.md#update_containerssh) script:

```sh
./update_containers.sh
```

- The script tags images to the commit from the [Remote Falcon GitHub](https://github.com/Remote-Falcon).

- If any newer changes are found from the current container(s) commit tag they will be displayed along with a prompt to update the container(s).

- If the tags are current the script will let you know there are no updates.

- When an update is accepted, a backup of your current compose.yaml is created and placed in the `remotefalcon-backups` directory.

- This allows for versioning of the RF containers and the ability to roll back the [compose.yaml](about/files.md#composeyaml) if an update breaks your Remote Falcon server.

- On AMD64 and ARM64, four backend images are pulled anonymously from the project's public multi-platform GHCR packages. The deployment-specific UI is built locally from the same platform commit. After all five images are prepared, Compose recreates all five application services together.

- During a legacy AMD64 or ARM64 upgrade, installations with `REPO` and `GITHUB_PAT` are offered a migration to the public backend images. Accepting disables the scheduled private `build.yml` workflow (and either older legacy workflow, when present), clears the private-builder settings, pulls the four public backends, and builds only the deployment-specific UI locally. Declining keeps the compatibility override. Other architectures currently build all application images locally.

- Before an all-service public update, the updater verifies that the same platform commit tag exists for all four backends. An incomplete release leaves the application containers unchanged. Interactive mode presents one decision for the coordinated five-service application release rather than prompting for each application separately.

- Before a coordinated public update or public-image migration, the updater requires at least 3584 MiB to be visible inside Linux, which corresponds to a VM configured with 4 GiB after normal guest overhead. With hypervisor memory ballooning, the configured maximum is not sufficient if the VM has been reduced to a lower minimum. These update paths stop before workflows, configuration, images, or containers are changed; direct UI rebuilds use the same memory preflight.

- MongoDB, Versity Gateway, NGINX, and Cloudflared use published upstream images. Their update output now says that those images are being pulled instead of incorrectly describing the operation as a local build.

## Updating Mongo, Versity Gateway, NGINX, and Cloudflared containers

Health checks can target one container, while the default remains all containers:

```sh
./health_check.sh                 # all services, after the default 10-second delay
./health_check.sh 0s plugins-api   # only plugins-api, without a delay
```

Infrastructure and individually requested image upgrades invoke the health script for only the service being upgraded. A coordinated public application update starts all five application services in one Compose operation and then checks each service; any failed check restores the previous images and Compose configuration for the entire five-service group. Each invocation allows up to 25 endpoint probes within a two-minute deadline, so services can finish starting without repeatedly launching the health script. The legacy `health` argument to `update_containers.sh` remains accepted; it does not trigger an additional full-stack check. Fresh installations run their complete health check after storage and routing are initialized.

For older plugins-api and viewer Compose configurations, the image updater adds the missing `QUARKUS_MONGODB_CONNECTION_STRING` runtime setting. This prevents newer Quarkus images from defaulting to MongoDB at `127.0.0.1` inside the application container. Existing explicit Quarkus connection settings are preserved.

For older control-panel configurations, the updater adds the required `DOMAIN` runtime setting and replaces nested `IMAGES_CDN_ENDPOINT=${IMAGES_CDN_ENDPOINT}` indirection with a Compose-expanded URL. This prevents Spring from receiving unresolved `${DOMAIN}` placeholders during startup.

Run the [update_containers](about/scripts.md#update_containerssh) script: 

```sh 
./update_containers.sh
```

- Displays the latest available releases for the containers.

- If an update is available a prompt will be displayed to update along with a link to the release notes.

- When an update is accepted, a backup of your current compose.yaml is created and place in the remotefalcon-backups directory.

- The script directly checks the versions in the containers themselves so it does not rely on the image tags in the [compose.yaml](about/files.md#composeyaml), but it does update the image tag in order to allow rolling back to previous versions if needed.

## Updating scripts and configuration templates

Public releases can be checked and installed without a GitHub account:

```sh
./update_scripts.sh --check
./update_scripts.sh
```

The updater always displays the currently installed version and the downloaded release version. If they match, it exits without changing files. To deliberately reinstall the same release and restore its managed files, run `./update_scripts.sh --force`.

For a PostHog relay rebuild on an existing installation, use `./update_scripts.sh` from your installation root, then run `./configure-rf.sh --rebuild-ui`. If Compose has reverted to `latest`, recover the pre-update Compose file from `remotefalcon-backups/scripts-*` and reinstall the templates with `./update_scripts.sh --force` before rebuilding. The updater carries the recovered image pins and full platform commit into the updated Compose file.

The updater downloads `cloudflared-remotefalcon.tar.gz` and `SHA256SUMS` from the latest GitHub Release, verifies the archive, runs shell syntax checks and the test suite, and backs up installed scripts and configuration before replacing them.

An update automatically applies the current `.env`, `compose.yaml`, and `default.conf` templates. Existing `.env` values and site-specific extra keys are merged into the new example. The new Compose structure is applied while preserving every existing service image reference, including an older CPU-compatible MongoDB version and pinned Remote Falcon commits. Docker Compose validates the merged result before any active configuration is replaced. The prior files remain in the dated `remotefalcon-backups/scripts-*` directory, and any later update failure restores them automatically.

The released `default.conf` replaces the active file so routing fixes apply automatically. Custom edits made directly to `compose.yaml` outside image references, or directly to `default.conf`, must be represented in the project templates or reapplied from the dated backup.

Running `update_scripts.sh` by itself changes configuration files but does not recreate running containers. Use the complete installer command below when the new configuration and container releases should be applied together.

The repository's public workflow builds the four AMD64/ARM64 backends without deployment secrets. The deprecated private image-builder compatibility path still uses `build.yml`; `run_workflow.sh` deploys only built Remote Falcon app services and restores prior images and Compose configuration after a failed deployment check.

Fresh Compose templates start NGINX, Cloudflared, MongoDB, and Versity Gateway at `latest`. During configuration, `update_containers.sh` starts each image, detects its concrete version, and replaces `latest` with that explicit tag for repeatable restarts and rollback. Existing installations preserve their current image references during script and template updates.

## Upgrading an installation without `update_scripts.sh`

Installations from before the release updater was added can be upgraded with the current installer. Before upgrading, make a filesystem or VM backup of the MongoDB and MinIO data directories named in `remotefalcon/.env`.

The installer can be run from any directory. During an upgrade it first checks the current directory and its parents, then searches the current user's home and common installation locations for a directory containing the managed scripts plus `remotefalcon/compose.yaml` and `remotefalcon/.env`. If more than one installation is found, it stops and asks you to select one with `--target`.

```sh
curl -fsSL --retry 3 \
  -o /tmp/cloudflared-remotefalcon-install.sh \
  https://raw.githubusercontent.com/Ne0n09/cloudflared-remotefalcon/main/install.sh
chmod +x /tmp/cloudflared-remotefalcon-install.sh
/tmp/cloudflared-remotefalcon-install.sh \
  --update
```

To override automatic discovery, add `--target /path/to/cloudflared-remotefalcon`. The upgrade also installs `jq` automatically with `apt-get`, `dnf`, `yum`, or `apk` when needed and stops if that installation fails. OpenSSL and the Docker Compose plugin are checked before installation files are changed.

The installer verifies the release archive, creates a dated configuration backup, preserves existing `.env` values and image references, and validates the merged Compose configuration before applying it. It then upgrades containers in a safe order, checks each changed service, migrates legacy MinIO objects to Versity Gateway, removes retired containers, and runs the complete health check.

When upgrading from older per-application images on AMD64 or ARM64, the installer pins all applications to one platform commit, pulls the four coordinated public backends, builds the deployment-specific UI locally, and only then recreates the application stack. Existing private-builder installations are prompted to migrate; accepting disables their scheduled private workflow and removes the `REPO`/`GITHUB_PAT` override, while declining retains the coordinated five-image workflow. For a non-interactive migration, set `RF_MIGRATE_PUBLIC_IMAGES=true` when running the installer. Other architectures build all five applications locally as one batch.

Versity Gateway initialization is a required upgrade step. The installer creates and verifies the configured image bucket, its owner, and its public-read policy before attempting a legacy MinIO migration or running the final health check. A bucket initialization failure stops the upgrade with the source MinIO data unchanged.

The retired MinIO container does not need to remain installed. If the known legacy MinIO volume still exists, the initializer temporarily starts `coollabsio/minio:latest` against that volume using the preserved `MINIO_ROOT_USER` and `MINIO_ROOT_PASSWORD` values. It mirrors the image bucket, verifies object paths and sizes, removes the temporary container, and retains the source volume under a dated `.migrated-*` name. If startup, copying, or verification fails, the original volume path is preserved.

If the current user cannot access Docker, the installer asks whether to add that user to the `docker` group before changing any installation files. Accepting requires the user's `sudo` password. The installer continues the upgrade immediately with Docker access. When it finishes, run `newgrp docker` in the original SSH session so subsequent Docker commands work without `sudo`; starting a new login session has the same effect. Docker group membership grants root-level privileges on the host, so decline the prompt if that access is not appropriate.

If a service fails its deployment check, its previous image and Compose configuration are restored. A failed MinIO migration leaves the source data unchanged; after a successful verified migration, the old data directory is retained with a dated `.migrated-*` name.

Existing `REPO` and `GITHUB_PAT` settings are reused only when the deprecated private-builder migration is declined. Otherwise AMD64 and ARM64 use anonymous public backend pulls plus a local UI build.

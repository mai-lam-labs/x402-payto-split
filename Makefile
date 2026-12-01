# x402-payto-split
#
# The host needs only make and Docker. Language toolchains, Solidity tools and chain tools run
# in ephemeral containers. Normal targets never pull images or access the network implicitly.

SHELL := /bin/sh
.DEFAULT_GOAL := help

PROJECT_DIR := $(CURDIR)
CACHE_DIR := $(PROJECT_DIR)/.cache
X402_EVM_DIR := /workspace/forks/x402/typescript/packages/mechanisms/evm

# Images are content-addressed. Changing this pin is a reviewed dependency update.
NODE_IMAGE := node:24-bookworm-slim@sha256:55fb5f5a527ea2c5c4a95f963e48ef90aa38c7b346054fdc8ee9957a2b55d205

# The official static compiler runs in the same pinned runner as Foundry. It is fetched only by
# the explicit solc-download target.
SOLC_VERSION := 0.8.39
SOLC_BUILD := commit.ce47f2c8
SOLC_FILE := solc-linux-amd64-v$(SOLC_VERSION)+$(SOLC_BUILD)
SOLC_URL := https://binaries.soliditylang.org/linux-amd64/$(SOLC_FILE)
SOLC_BYTES := 15843152
SOLC_SHA256 := b8b0642d46838575d3177628b685564b52f51f2aee546cb4dce781951d23c666
SOLC_PATH := $(CACHE_DIR)/tools/solc/$(SOLC_VERSION)/solc

# One stable Foundry release archive supplies anvil, forge, cast and chisel. It is downloaded only
# by the explicit foundry-download target, never by an ordinary build or test target.
FOUNDRY_VERSION := v1.10.1
FOUNDRY_ARCHIVE := foundry_v1.10.1_linux_amd64.tar.gz
FOUNDRY_URL := https://github.com/foundry-rs/foundry/releases/download/$(FOUNDRY_VERSION)/$(FOUNDRY_ARCHIVE)
FOUNDRY_ARCHIVE_BYTES := 131411237
FOUNDRY_ARCHIVE_SHA256 := 577ba5548f74748c7e75bd324a98084b8812b1a34001b5c9527c832975ad06bc
FOUNDRY_ARCHIVE_PATH := $(CACHE_DIR)/downloads/$(FOUNDRY_ARCHIVE)
FOUNDRY_DIR := $(CACHE_DIR)/tools/foundry/$(FOUNDRY_VERSION)
# Extracted executable hashes are filled from, and then pinned alongside, the verified archive.
ANVIL_SHA256 := be552088ee93152e2d677bd3041218a3da3b966c6df0b9d77adc31e14b3996cf
FORGE_SHA256 := 69cd4a23d3d04692d0b101df0b7a9a9d7bc29339bdf24f8fdcad9afd0e1656ac
CAST_SHA256 := 4f8ed01a4917154f87096cf1544fc05c400e5808ce4107e0a1598f55bb157fc7
CHISEL_SHA256 := 8d1ce03c12a3f34eb4a79f091240e4bf6dbacb13ea83997cd7463b7eb85a229c

# The x402 workspace requires exactly this pnpm (its package.json "packageManager"). The release
# tarball from the npm registry is self-contained; it is fetched only by pnpm-download.
PNPM_VERSION := 11.1.1
PNPM_FILE := pnpm-$(PNPM_VERSION).tgz
PNPM_URL := https://registry.npmjs.org/pnpm/-/$(PNPM_FILE)
PNPM_BYTES := 4223291
PNPM_SHA256 := 05b282d06332295c736f0b20c8bdf185325bf1bca682c91ed81154a3c6851cc0
PNPM_DIR := $(CACHE_DIR)/tools/pnpm/$(PNPM_VERSION)
PNPM := node /workspace/.cache/tools/pnpm/$(PNPM_VERSION)/package/bin/pnpm.cjs
PNPM_STORE_DIR := $(CACHE_DIR)/npm/pnpm-store
X402_NODE_MODULES_DIR := $(CACHE_DIR)/x402-node_modules
X402_WORKSPACE_DIR := /workspace/forks/x402/typescript

# The x402 commit this repository's fork is based on. The stranding reproduction runs the SDK
# exactly as published at this commit.
X402_UPSTREAM_COMMIT := 4ca731b487f9b78888baddbaf6a0fa949021ba74

# Bootstrap targets are the only ones that use the network. Set BOOTSTRAP_NETWORK=none to prove
# that a bootstrap needs nothing beyond what is already in .cache/.
BOOTSTRAP_NETWORK ?= bridge

# Runs the "build" script of the package in the current directory, as its package.json defines
# it, with the package's own tools on PATH. For use inside a single-quoted sh -c in the container.
# It does not go through pnpm, whose pre-run dependency check tries to reinstall.
X402_PACKAGE_BUILD = PATH="$$PWD/node_modules/.bin:$$PATH" \
	sh -euc "$$(node -p "require(\"./package.json\").scripts.build")"

# Docker creates a missing bind-mount point as root. Creating both ends first keeps every file in
# the checkout owned by the invoking user.
X402_MOUNT_POINTS = mkdir -p "$(X402_NODE_MODULES_DIR)" "$(PNPM_STORE_DIR)" \
	"$(PROJECT_DIR)/forks/x402/typescript/node_modules"

# General offline runner.
RUNNER = docker run --rm --pull=never --network none \
	--user "$$(id -u):$$(id -g)" -e HOME=/tmp/home \
	-v "$(PROJECT_DIR):/workspace" -w /workspace $(NODE_IMAGE)
DOWNLOAD_RUNNER = docker run --rm --pull=never --network $(BOOTSTRAP_NETWORK) \
	--user "$$(id -u):$$(id -g)" -e HOME=/tmp/home \
	-v "$(PROJECT_DIR):/workspace" -w /workspace $(NODE_IMAGE)
FOUNDRY_RUNNER = docker run --rm --pull=never --network none \
	--user "$$(id -u):$$(id -g)" -e HOME=/tmp/home \
	-e FOUNDRY_CACHE_PATH=/workspace/.cache/foundry \
	-e FOUNDRY_SOLC=/workspace/.cache/tools/solc/$(SOLC_VERSION)/solc \
	-e FOUNDRY_OFFLINE=true \
	-e FOUNDRY_DISABLE_NIGHTLY_WARNING=true \
	-v "$(PROJECT_DIR):/workspace" -w /workspace $(NODE_IMAGE)
X402_RUNNER = $(X402_MOUNT_POINTS) && docker run --rm --pull=never --network none \
	--user "$$(id -u):$$(id -g)" -e HOME=/tmp/home \
	-v "$(PROJECT_DIR):/workspace" \
	-v "$(X402_NODE_MODULES_DIR):$(X402_WORKSPACE_DIR)/node_modules" \
	-w $(X402_EVM_DIR) $(NODE_IMAGE)

.PHONY: help bootstrap bootstrap-plan clean image-pull foundry-download solc-download \
	pnpm-download x402-deps x402-core-build x402-upstream-commit x402-status toolchain-status \
	toolchain-versions verify-tools verify-vendor build test fmt fmt-check vectors vectors-check \
	deployment deployment-check release-artifacts x402-vector-test x402-typecheck x402-format \
	x402-format-check x402-test x402-lint x402-build check repro-stranding e2e gas

help:
	@echo "Targets:"
	@echo "  bootstrap-plan  show the exact pinned images/artifacts and what is already cached"
	@echo "  bootstrap       fetch and install everything a clean checkout needs (uses the network)"
	@echo "  image-pull      pull the pinned runner image if it is not present"
	@echo "  foundry-download explicitly download, verify and extract the pinned Foundry release"
	@echo "  solc-download   explicitly download and verify the pinned static Solidity compiler"
	@echo "  pnpm-download   explicitly download, verify and extract the pinned pnpm release"
	@echo "  x402-deps       install the x402 EVM package's dependencies from its lockfile"
	@echo "  x402-core-build build the x402 core package the EVM package depends on (offline)"
	@echo "  x402-upstream-commit fetch the upstream x402 commit the reproduction compares against"
	@echo "  toolchain-status check whether the pinned Docker images and tool files are present"
	@echo "  x402-status     check whether the x402 dependencies and core build are present"
	@echo "  toolchain-versions print Foundry and solc versions inside the pinned runner container"
	@echo "  verify-tools    verify cached standalone tools by checksum, entirely in Docker"
	@echo "  verify-vendor   verify vendored on-chain runtime bytecode, entirely offline"
	@echo "  build           compile the contracts offline in the pinned runner"
	@echo "  test            run the Forge contract tests offline in the pinned runner"
	@echo "  fmt             format Solidity sources in the pinned runner"
	@echo "  fmt-check       check Solidity formatting without modifying files"
	@echo "  deployment      regenerate provisional CREATE2 manifest and exact calldata"
	@echo "  deployment-check verify provisional CREATE2 files against a fresh build"
	@echo "  vectors         regenerate the language-neutral forwarder split vectors"
	@echo "  vectors-check   check vectors against the TypeScript reference encoding"
	@echo "  x402-vector-test run the focused x402 TypeScript conformance test offline"
	@echo "  x402-typecheck  type-check the x402 EVM package offline"
	@echo "  x402-lint       run the x402 EVM package's lint rules on the split files"
	@echo "  x402-build      build the x402 EVM package and check the split entry points exist"
	@echo "  x402-test       run the whole x402 EVM unit suite offline"
	@echo "  e2e             run client, server and facilitator end to end on a local chain"
	@echo "  gas             measure settlement gas on a local chain under each of GAS_HARDFORKS"
	@echo "  check           verify tools, formatting, build, tests and the end-to-end run"
	@echo "  repro-stranding show an unmodified x402 client stranding funds under PR #2886 rev 3"
	@echo "  release-artifacts write the release files and SHA256SUMS to dist/release/ (offline)"
	@echo "  clean           remove dist/ build outputs; never removes .cache/"

# Some toolchains deliberately make cache/output files read-only. Run cleanup as container root
# so ownership and modes inside bind-mounted output never require host-side repair. Cache removal
# is intentionally not part of this target.
clean:
	@docker run --rm --pull=never --network none \
		-v "$(PROJECT_DIR):/workspace" $(NODE_IMAGE) \
		sh -euc 'rm -rf /workspace/dist'

# Read-only and offline. This target does not pull, download or modify anything.
bootstrap-plan:
	@echo "Pinned runner image:  $(NODE_IMAGE)"
	@docker image inspect "$(NODE_IMAGE)" >/dev/null 2>&1 \
		&& echo "  cached: yes" \
		|| echo "  cached: no (an explicit bootstrap download will be required)"
	@echo "Pinned solc file:     $(SOLC_URL)"
	@echo "  expected bytes:     $(SOLC_BYTES)"
	@echo "  sha256:             $(SOLC_SHA256)"
	@test -x "$(SOLC_PATH)" \
		&& echo "  cached solc: yes" \
		|| echo "  cached solc: no (run make solc-download; $(SOLC_BYTES) bytes)"
	@echo "Pinned Foundry file:  $(FOUNDRY_URL)"
	@echo "  expected bytes:     $(FOUNDRY_ARCHIVE_BYTES)"
	@echo "  archive sha256:     $(FOUNDRY_ARCHIVE_SHA256)"
	@test -x "$(FOUNDRY_DIR)/anvil" \
		&& echo "  cached anvil: yes" \
		|| echo "  cached anvil: no (the pinned Foundry archive will be required)"
	@echo "Pinned pnpm file:     $(PNPM_URL)"
	@echo "  expected bytes:     $(PNPM_BYTES)"
	@echo "  sha256:             $(PNPM_SHA256)"
	@test -f "$(PNPM_DIR)/package/bin/pnpm.cjs" \
		&& echo "  cached pnpm: yes" \
		|| echo "  cached pnpm: no (run make pnpm-download; $(PNPM_BYTES) bytes)"
	@echo "x402 dependencies:    forks/x402/typescript/pnpm-lock.yaml, filtered to @x402/evm"
	@test -x "$(PROJECT_DIR)/forks/x402/typescript/packages/mechanisms/evm/node_modules/.bin/vitest" \
		&& echo "  installed: yes" \
		|| echo "  installed: no (run make x402-deps; the download size depends on the pnpm store in .cache/)"
	@test -f "$(PROJECT_DIR)/forks/x402/typescript/packages/core/dist/esm/index.mjs" \
		&& echo "  core build: yes" \
		|| echo "  core build: no (run make x402-core-build; offline)"
	@echo "Upstream x402 commit: $(X402_UPSTREAM_COMMIT)"
	@git -C forks/x402 cat-file -e "$(X402_UPSTREAM_COMMIT)^{commit}" 2>/dev/null \
		&& echo "  present: yes" \
		|| echo "  present: no (run make x402-upstream-commit; one shallow fetch)"

# Everything a clean checkout needs, in order. This is the only target chain that uses the
# network. Every download is pinned by size and SHA-256 or by the checked-in lockfile, and nothing
# already present in .cache/ is fetched again.
bootstrap: image-pull foundry-download solc-download pnpm-download x402-deps x402-core-build \
	x402-upstream-commit verify-tools

# Ordinary targets never pull. This one pulls the digest-pinned image only when it is absent.
image-pull:
	@docker image inspect "$(NODE_IMAGE)" >/dev/null 2>&1 \
		&& echo "Runner image is present: $(NODE_IMAGE)" \
		|| docker pull "$(NODE_IMAGE)"

# The pnpm release is verified by byte count and SHA-256 before it is unpacked, offline.
pnpm-download:
	@echo "Downloading $(PNPM_BYTES) bytes from $(PNPM_URL)"
	@$(DOWNLOAD_RUNNER) node tools/fetch.mjs \
		"$(PNPM_URL)" "/workspace/.cache/downloads/$(PNPM_FILE)" \
		"$(PNPM_SHA256)" "$(PNPM_BYTES)"
	@$(RUNNER) sh -euc \
		'mkdir -p "/workspace/.cache/tools/pnpm/$(PNPM_VERSION)"; \
		tar -xzf "/workspace/.cache/downloads/$(PNPM_FILE)" \
		  -C "/workspace/.cache/tools/pnpm/$(PNPM_VERSION)"'

# Installs the x402 EVM package and the workspace packages it depends on, exactly as the fork's
# lockfile pins them. Packages already in the project-local pnpm store are not downloaded again.
# pnpm links each package's own node_modules inside the fork's tree; upstream's .gitignore covers
# those directories.
x402-deps:
	@test -f "$(PNPM_DIR)/package/bin/pnpm.cjs" || { echo "run make pnpm-download first"; exit 1; }
	@$(X402_MOUNT_POINTS) && docker run --rm --pull=never --network $(BOOTSTRAP_NETWORK) \
		--user "$$(id -u):$$(id -g)" -e HOME=/tmp/home -e CI=true \
		-v "$(PROJECT_DIR):/workspace" \
		-v "$(X402_NODE_MODULES_DIR):$(X402_WORKSPACE_DIR)/node_modules" \
		-v "$(PNPM_STORE_DIR):/cache/pnpm-store" \
		-w $(X402_WORKSPACE_DIR) $(NODE_IMAGE) \
		$(PNPM) install --frozen-lockfile --prefer-offline --store-dir /cache/pnpm-store \
		  --filter "@x402/evm..."

# The EVM package imports @x402/core through its built output.
x402-core-build:
	@$(X402_MOUNT_POINTS) && docker run --rm --pull=never --network none \
		--user "$$(id -u):$$(id -g)" -e HOME=/tmp/home -e CI=true \
		-v "$(PROJECT_DIR):/workspace" \
		-v "$(X402_NODE_MODULES_DIR):$(X402_WORKSPACE_DIR)/node_modules" \
		-w $(X402_WORKSPACE_DIR)/packages/core $(NODE_IMAGE) \
		sh -euc '$(X402_PACKAGE_BUILD)'

# A shallow submodule clone does not contain the upstream commit. This uses host git.
x402-upstream-commit:
	@git -C forks/x402 cat-file -e "$(X402_UPSTREAM_COMMIT)^{commit}" 2>/dev/null \
		&& echo "Upstream x402 commit is present: $(X402_UPSTREAM_COMMIT)" \
		|| git -C forks/x402 fetch --depth 1 origin "$(X402_UPSTREAM_COMMIT)"

# Presence only; no network. Fails with the command that provides what is missing.
x402-status:
	@test -x "$(PROJECT_DIR)/forks/x402/typescript/packages/mechanisms/evm/node_modules/.bin/vitest" \
		|| { echo "x402 dependencies are not installed; run make bootstrap"; exit 1; }
	@test -f "$(PROJECT_DIR)/forks/x402/typescript/packages/core/dist/esm/index.mjs" \
		|| { echo "the x402 core package is not built; run make bootstrap"; exit 1; }

# This is the only networked Foundry target. The downloader verifies the byte count and SHA-256
# before atomically installing the archive. Extraction then runs offline in the same pinned image.
foundry-download:
	@echo "Downloading $(FOUNDRY_ARCHIVE_BYTES) bytes from $(FOUNDRY_URL)"
	@$(DOWNLOAD_RUNNER) node tools/fetch.mjs \
		"$(FOUNDRY_URL)" "/workspace/.cache/downloads/$(FOUNDRY_ARCHIVE)" \
		"$(FOUNDRY_ARCHIVE_SHA256)" "$(FOUNDRY_ARCHIVE_BYTES)"
	@$(RUNNER) sh -euc \
		'mkdir -p "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)"; \
		tar -xzf "/workspace/.cache/downloads/$(FOUNDRY_ARCHIVE)" \
		  -C "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)" anvil forge cast chisel; \
		cd "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)"; \
		chmod 0755 anvil forge cast chisel; \
		sha256sum anvil forge cast chisel'

# This is the only networked compiler target. The binary comes from Solidity's official binary
# repository and is installed only after its exact byte count and SHA-256 have been verified.
solc-download:
	@echo "Downloading $(SOLC_BYTES) bytes from $(SOLC_URL)"
	@$(DOWNLOAD_RUNNER) node tools/fetch.mjs \
		"$(SOLC_URL)" "/workspace/.cache/downloads/$(SOLC_FILE)" \
		"$(SOLC_SHA256)" "$(SOLC_BYTES)"
	@$(RUNNER) sh -euc \
		'mkdir -p "/workspace/.cache/tools/solc/$(SOLC_VERSION)"; \
		cp "/workspace/.cache/downloads/$(SOLC_FILE)" \
		  "/workspace/.cache/tools/solc/$(SOLC_VERSION)/solc"; \
		chmod 0755 "/workspace/.cache/tools/solc/$(SOLC_VERSION)/solc"; \
		echo "$(SOLC_SHA256)  /workspace/.cache/tools/solc/$(SOLC_VERSION)/solc" | sha256sum -c -'

# Presence only; no network. Fails if a required cached image/tool is absent.
toolchain-status:
	@docker image inspect "$(NODE_IMAGE)" >/dev/null 2>&1 \
		|| { echo "the pinned runner image is not present; run make bootstrap"; exit 1; }
	@test -x "$(SOLC_PATH)" \
		|| { echo "the pinned solc is not installed; run make bootstrap"; exit 1; }
	@for tool in anvil forge cast chisel; do \
		test -x "$(FOUNDRY_DIR)/$$tool" \
		|| { echo "the pinned Foundry $$tool is not installed; run make bootstrap"; exit 1; }; \
	done
	@echo "Pinned runner, solc and Foundry tools are available locally."

toolchain-versions: toolchain-status
	@$(RUNNER) sh -euc \
		'for tool in anvil forge cast chisel; do \
		  "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/$$tool" --version; \
		done; \
		"/workspace/.cache/tools/solc/$(SOLC_VERSION)/solc" --version'

# The checksum operation itself runs inside the pinned runner against the project-local cache.
verify-tools: toolchain-status
	@$(RUNNER) sh -euc \
		'cd "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)"; \
		echo "$(ANVIL_SHA256)  anvil" | sha256sum -c -; \
		echo "$(FORGE_SHA256)  forge" | sha256sum -c -; \
		echo "$(CAST_SHA256)  cast" | sha256sum -c -; \
		echo "$(CHISEL_SHA256)  chisel" | sha256sum -c -; \
		echo "$(SOLC_SHA256)  /workspace/.cache/tools/solc/$(SOLC_VERSION)/solc" | sha256sum -c -'

verify-vendor:
	@$(RUNNER) node tools/verify-onchain.mjs vendor/onchain/ethereum/manifest.json

build: toolchain-status
	@$(FOUNDRY_RUNNER) "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/forge" build

test: toolchain-status
	@$(FOUNDRY_RUNNER) "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/forge" test

fmt: toolchain-status
	@$(FOUNDRY_RUNNER) "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/forge" fmt

fmt-check: toolchain-status
	@$(FOUNDRY_RUNNER) "/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/forge" fmt --check

deployment: build
	@$(X402_RUNNER) node_modules/.bin/tsx scripts/generate-forwarder-split-deployment.ts

# The files of a release: the checked-in deployment files, vectors and specification, plus the ABI,
# runtime code and solc standard JSON input derived from the build. The script compiles that input
# with the pinned solc and fails unless it reproduces the Forge build byte for byte.
release-artifacts: build
	@$(RUNNER) node tools/release-artifacts.mjs "/workspace/.cache/tools/solc/$(SOLC_VERSION)/solc" $(RELEASE_TAG)

deployment-check: build
	@$(X402_RUNNER) node_modules/.bin/tsx scripts/generate-forwarder-split-deployment.ts --check

vectors: deployment
	@$(X402_RUNNER) node_modules/.bin/tsx scripts/generate-forwarder-split-vector.ts

vectors-check: deployment-check
	@$(X402_RUNNER) node_modules/.bin/tsx scripts/generate-forwarder-split-vector.ts --check

# Every x402 SDK file this repository adds or changes for the split scheme.
X402_SPLIT_FILES := src/index.ts src/split test/unit/split \
	scripts/generate-forwarder-split-deployment.ts scripts/generate-forwarder-split-vector.ts

x402-vector-test: build
	@$(X402_RUNNER) node_modules/.bin/vitest run test/unit/split

# The whole unit suite of the x402 EVM package, so a change for the split scheme cannot break
# another scheme unnoticed. It includes the split tests.
x402-test: build
	@$(X402_RUNNER) node_modules/.bin/vitest run test/unit

x402-typecheck:
	@$(X402_RUNNER) node_modules/.bin/tsc --noEmit -p tsconfig.json --lib ES2022,DOM

# The package's own lint rules, on the files this repository adds or changes.
x402-lint:
	@$(X402_RUNNER) node_modules/.bin/eslint $(X402_SPLIT_FILES)

# Builds the package as it is published, which is what produces the split/client, split/server and
# split/facilitator entry points declared in its package.json. It runs the package's own build
# script, so it gets the memory limit and the declaration-mirroring step upstream uses.
x402-build: x402-status
	@$(X402_RUNNER) sh -euc '$(X402_PACKAGE_BUILD) >/tmp/x402-build.log 2>&1 \
		  || { cat /tmp/x402-build.log; exit 1; }; \
		for entry in client server facilitator; do \
		  for file in esm/split/$$entry/index.mjs esm/split/$$entry/index.d.mts \
		              cjs/split/$$entry/index.js cjs/split/$$entry/index.d.ts; do \
		    test -f "dist/$$file" \
		      || { echo "the build did not produce dist/$$file"; exit 1; }; \
		  done; \
		done; echo "x402 EVM package built with the split entry points."'

x402-format:
	@$(X402_RUNNER) node_modules/.bin/prettier --write $(X402_SPLIT_FILES)

x402-format-check:
	@$(X402_RUNNER) node_modules/.bin/prettier --check $(X402_SPLIT_FILES)

check: toolchain-status x402-status verify-tools verify-vendor fmt-check x402-format-check \
	deployment-check vectors-check build test x402-typecheck x402-lint x402-build x402-test e2e

# End-to-end run of the split scheme: reference client, resource server and facilitator against the
# vendored USDC runtime and the forwarder at its published address. Anvil runs in the same
# container and is reached over loopback, so the target stays offline.
e2e: build x402-status
	@$(X402_MOUNT_POINTS) && docker run --rm --pull=never --network none \
	  --user "$$(id -u):$$(id -g)" -e HOME=/tmp/home \
	  -v "$(PROJECT_DIR):/workspace" \
	  -v "$(X402_NODE_MODULES_DIR):$(X402_WORKSPACE_DIR)/node_modules" \
	  -w /workspace $(NODE_IMAGE) sh -euc \
	  '"/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/anvil" --chain-id 1 --silent & pid=$$!; \
	  trap "kill $$pid 2>/dev/null || true" EXIT; \
	  $(X402_EVM_DIR)/node_modules/.bin/tsx e2e/split.ts'

# Measures the gas of one settlement of each kind, and where the difference from a plain `exact`
# settlement goes, under each hardfork in GAS_HARDFORKS. Prints Markdown for the Gas section of
# DESIGN.md. Anvil runs in the container with step tracing, as in e2e, so the target stays offline.
GAS_HARDFORKS ?= paris prague osaka amsterdam

gas: build x402-status
	@$(X402_MOUNT_POINTS) && for fork in $(GAS_HARDFORKS); do \
	  docker run --rm --pull=never --network none \
	    --user "$$(id -u):$$(id -g)" -e HOME=/tmp/home -e FORK="$$fork" \
	    -v "$(PROJECT_DIR):/workspace" \
	    -v "$(X402_NODE_MODULES_DIR):$(X402_WORKSPACE_DIR)/node_modules" \
	    -w /workspace $(NODE_IMAGE) sh -euc \
	    '"/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/anvil" --chain-id 1 --silent \
	      --steps-tracing --hardfork "$$FORK" & pid=$$!; \
	    trap "kill $$pid 2>/dev/null || true" EXIT; \
	    $(X402_EVM_DIR)/node_modules/.bin/tsx e2e/gas.ts "$$FORK"' || exit 1; \
	done

# Reproduces the stranding hazard of PR #2886 revision 3 using the x402 SDK exactly as upstream
# published it. Every tracked SDK file this checkout has modified is replaced, inside the container
# only, by its version at X402_UPSTREAM_COMMIT; the working tree is not touched. Host git reads
# those versions. Anvil runs in the same container and is reached over loopback, so the target
# stays offline.
REPRO_UPSTREAM_DIR := $(CACHE_DIR)/repro-upstream

repro-stranding: build x402-status
	@set -eu; $(X402_MOUNT_POINTS); mounts=""; \
	git -C forks/x402 cat-file -e "$(X402_UPSTREAM_COMMIT)^{commit}" 2>/dev/null \
	  || { echo "the upstream x402 commit is missing; run make x402-upstream-commit"; exit 1; }; \
	for f in $$(git -C forks/x402 diff --name-only --diff-filter=M $(X402_UPSTREAM_COMMIT) -- typescript/packages); do \
	  mkdir -p "$(REPRO_UPSTREAM_DIR)/$$(dirname "$$f")"; \
	  git -C forks/x402 show "$(X402_UPSTREAM_COMMIT):$$f" > "$(REPRO_UPSTREAM_DIR)/$$f"; \
	  mounts="$$mounts -v $(REPRO_UPSTREAM_DIR)/$$f:/workspace/forks/x402/$$f:ro"; \
	done; \
	docker run --rm --pull=never --network none \
	  --user "$$(id -u):$$(id -g)" -e HOME=/tmp/home \
	  -e X402_COMMIT=$(X402_UPSTREAM_COMMIT) \
	  -v "$(PROJECT_DIR):/workspace" \
	  -v "$(X402_NODE_MODULES_DIR):$(X402_WORKSPACE_DIR)/node_modules" \
	  $$mounts -w /workspace $(NODE_IMAGE) sh -euc \
	  '"/workspace/.cache/tools/foundry/$(FOUNDRY_VERSION)/anvil" --chain-id 1 --silent & pid=$$!; \
	  trap "kill $$pid 2>/dev/null || true" EXIT; \
	  $(X402_EVM_DIR)/node_modules/.bin/tsx repro/legacy-client-stranding.ts'

SHELL := /bin/bash -o pipefail
.SILENT:

RUNTIME := internal/automation/runtime
RUNTIME_BUNDLE := build/runtime/main.jsbundle
RUNTIME_BUNDLE_INPUTS := $(shell find $(RUNTIME)/src $(RUNTIME)/patches -type f) $(addprefix $(RUNTIME)/,package.json app.json babel.config.js metro.config.js metro.transformer.js slots.mjs) package.json bun.lock

lib: runtime
	go run ./internal/cmd/build_libswipt

# The piano service ships as a build product, so its fixes (multi-finger
# chords, no probe build) live in scripts/engine/patch-sky-piano.py and are
# applied here; the step is a no-op once the bundled swiplet carries the
# version it targets.
.PHONY: sky-piano
sky-piano:
	python3 scripts/engine/patch-sky-piano.py

.PHONY: server
server:
	go build -trimpath -o build/swipt-server ./cmd/swipt-server

runtime:
	bun install --frozen-lockfile
	cd $(RUNTIME) && bun build.mjs

encodings:
	cd $(RUNTIME) && bun encodings.mjs

proto:
	rm -rf cli/src/proto
	node_modules/.bin/buf generate

$(RUNTIME_BUNDLE): $(RUNTIME_BUNDLE_INPUTS)
	mkdir -p build/runtime
	cd $(RUNTIME) && CI=1 bun expo export:embed --platform ios --dev false --minify false --entry-file src/app/index.tsx --bundle-output ../../../build/runtime/main.js --assets-dest ../../../build/runtime/assets
	node_modules/hermes-compiler/hermesc/osx-bin/hermesc -emit-binary -O -w -out $@ build/runtime/main.js

runtime_bundle: $(RUNTIME_BUNDLE)

build_ios: runtime_bundle
	xcodebuild build -skipMacroValidation -derivedDataPath build/DerivedData $(XCODEBUILD_FLAGS) -scheme SkyAutoPiano -configuration Debug -destination 'generic/platform=iOS' | xcbeautify | grep -A 10 -e "Build Succeeded" -e "BUILD FAILED" -e "❌"

build_macos:
	xcodebuild build -skipMacroValidation -derivedDataPath build/DerivedData $(XCODEBUILD_FLAGS) -scheme 'SkyAutoPiano macOS' -configuration Debug -destination 'generic/platform=macOS' | xcbeautify | grep -A 10 -e "Build Succeeded" -e "BUILD FAILED" -e "❌"

build_ios_ipa: lib sky-piano
	bun dev frameworks
	$(MAKE) archive_ios_ipa

archive_ios_ipa: runtime_bundle sky-piano
	rm -rf build/SkyAutoPiano-iOS.xcarchive build/Payload build/SkyAutoPiano.ipa
	xcodebuild archive -skipMacroValidation -derivedDataPath build/DerivedData $(XCODEBUILD_FLAGS) -scheme SkyAutoPiano -configuration Release -destination 'generic/platform=iOS' -archivePath build/SkyAutoPiano-iOS.xcarchive \
		CODE_SIGNING_ALLOWED=NO | xcbeautify
	mkdir build/Payload
	cp -R build/SkyAutoPiano-iOS.xcarchive/Products/Applications/SkyAutoPiano.app build/Payload/
	cd build && zip -qry SkyAutoPiano.ipa Payload
	rm -rf build/Payload

altstore_icon:
	rm -rf build/altstore
	mkdir -p build/altstore
	# SkyAutoPiano: the app icon is a classic full-bleed appiconset (no .icon package),
	# so the AltStore icon is cropped from the 1024 marketing image directly.
	# AltStore draws icons on a white background, clipped to a circle or a height/5 corner radius
	# (AltStore fafd76e, AltStore/Components/AppIconImageView.swift:46-65); the source is
	# full-bleed, so no transparent corners or edge highlight can show up as a white border.
	sips -z 512 512 SkyAutoPiano/Assets.xcassets/AppIcon.appiconset/icon-1024.png --out build/altstore/icon.png > /dev/null

altstore_source: altstore_icon
	go run ./internal/cmd/build_altstore_source

fmt:
	golangci-lint fmt
	bun fmt
	go run ./internal/cmd/format_xcstrings $$(find SkyAutoPiano -name '*.xcstrings')

lint:
	golangci-lint run ./...
	! grep -n 'localizedDescription' internal/graphics/*.m | grep -v '^internal/graphics/SWError.m'
	! grep -nE '[eE]rror:nil' internal/graphics/*.m | grep -vE 'removeItemAtURL|regularExpressionWithPattern|NSJSONSerialization'

lint_install:
	go install -v github.com/golangci/golangci-lint/v2/cmd/golangci-lint@latest

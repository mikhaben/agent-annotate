SHELL := /bin/zsh
ENGINE := ../Viky/viky-engine
APP := build/Annotate.app
ICON := build/AppIcon.icns
ICON_CATALOG := assets/Assets.car
APP_BINARY := build/agent-annotate
FIXTURE := build/AgentAnnotateFixture
RUST_LIB := target/release/libagent_annotate_core.a
SWIFT_BUILD := swift build --explicit-target-dependency-import-check error

.PHONY: all bundle icon icon-catalog check source-check doc-links rust-check swift-check fixture bridge app-binary fixture-binary
all: bundle

bundle: app-binary $(ICON) $(ICON_CATALOG) Sources/Info.plist
	@identity=$$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !found { print $$2; found = 1 }'); \
		if test -z "$$identity"; then echo 'No Apple Development signing identity: signing ad hoc, so macOS asks for screen and microphone access again after each rebuild.' >&2; identity=-; fi; \
		rm -rf "$(APP)" && \
		mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources" && \
		cp "$(ICON)" "$(APP)/Contents/Resources/AppIcon.icns" && \
		cp "$(ICON_CATALOG)" "$(APP)/Contents/Resources/Assets.car" && \
		cp "$(APP_BINARY)" "$(APP)/Contents/MacOS/agent-annotate" && \
		cp Sources/Info.plist "$(APP)/Contents/Info.plist" && \
		codesign --force --sign "$$identity" "$(APP)"

icon: $(ICON)

$(ICON): assets/app-icon.png Makefile
	rm -rf build/AppIcon.iconset
	mkdir -p build/AppIcon.iconset
	for size in 16 32 128 256 512; do \
		sips -s format png -z $$size $$size "$<" --out build/AppIcon.iconset/icon_$${size}x$${size}.png > /dev/null || exit 1; \
		sips -s format png -z $$((size * 2)) $$((size * 2)) "$<" --out build/AppIcon.iconset/icon_$${size}x$${size}@2x.png > /dev/null || exit 1; \
	done
	iconutil -c icns build/AppIcon.iconset -o $(ICON)

icon-catalog:
	rm -rf build/icon-catalog
	mkdir -p build/icon-catalog
	xcrun actool "$(CURDIR)/assets/AppIcon.icon" --compile "$(CURDIR)/build/icon-catalog" --app-icon AppIcon --platform macosx --target-device mac --minimum-deployment-target 15.0 --output-partial-info-plist "$(CURDIR)/build/icon-catalog/partial.plist" --errors --warnings > /dev/null
	cp build/icon-catalog/Assets.car $(ICON_CATALOG)

bridge:
	@test -f "$(ENGINE)/scripts/build-rust-bridge.sh" || { echo "Missing Viky Engine. Expected a checkout at $(abspath $(ENGINE))." >&2; exit 1; }
	cd "$(ENGINE)" && bash scripts/build-rust-bridge.sh

$(RUST_LIB): Cargo.toml Cargo.lock $(wildcard src/*.rs)
	cargo build --release --locked
	touch $(RUST_LIB)
	rm -f .build/debug/agent-annotate .build/debug/AgentAnnotateFixture .build/release/agent-annotate .build/release/AgentAnnotateFixture

app-binary: bridge $(RUST_LIB)
	mkdir -p build
	$(SWIFT_BUILD) -c release --product agent-annotate
	cp "$$($(SWIFT_BUILD) -c release --show-bin-path)/agent-annotate" $(APP_BINARY)

fixture-binary: bridge $(RUST_LIB)
	mkdir -p build
	$(SWIFT_BUILD) --product AgentAnnotateFixture -Xswiftc -enable-testing
	cp "$$($(SWIFT_BUILD) --show-bin-path)/AgentAnnotateFixture" $(FIXTURE)

source-check:
	python3 scripts/check-source.py
	python3 scripts/check-links.py

doc-links:
	python3 scripts/check-links.py --fix

rust-check:
	cargo fmt --check
	cargo clippy --all-targets --locked -- -D warnings
	cargo test --locked

swift-check: fixture-binary
	./$(FIXTURE) --check
	./$(FIXTURE) --review-regressions
	./$(FIXTURE) --public-interface
	./$(FIXTURE) --last-gesture
	./$(FIXTURE) --voice
	./$(FIXTURE) --settings
	./$(FIXTURE) --transformations
	./$(FIXTURE) --journey
	./$(FIXTURE) --toolbar
	./$(FIXTURE) --select
	./$(FIXTURE) --screenshots
	./$(FIXTURE) --shortcuts
	./$(FIXTURE) --history
	./$(FIXTURE) --frames finish
	./$(FIXTURE) --frames history

fixture: fixture-binary
	@test -n "$(OUT)" || (echo 'Set OUT to the receipt directory.' >&2; exit 2)
	mkdir -p "$(OUT)"
	./$(FIXTURE) --export "$(OUT)/dock.png" > "$(OUT)/result.json.tmp"
	mv "$(OUT)/result.json.tmp" "$(OUT)/result.json"
	./$(FIXTURE) --export-settings "$(OUT)"

check: source-check bridge rust-check swift-check app-binary $(ICON)
	plutil -lint Sources/Info.plist
	./$(FIXTURE) --check-bundle-info Sources/Info.plist $(APP_BINARY) $(ICON)

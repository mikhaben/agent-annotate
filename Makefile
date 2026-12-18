SHELL := /bin/zsh
ENGINE := ../Viky/viky-engine
APP := build/Agent Annotate.app
APP_BINARY := build/agent-annotate
FIXTURE := build/AgentAnnotateFixture
RUST_LIB := target/release/libagent_annotate_core.a
SWIFT_BUILD := swift build --explicit-target-dependency-import-check error

.PHONY: all bundle check source-check rust-check swift-check fixture bridge app-binary fixture-binary
all: bundle

bundle: app-binary Sources/Info.plist
	@identity=$$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !found { print $$2; found = 1 }'); \
		if test -z "$$identity"; then echo 'No Apple Development signing identity: signing ad hoc, so macOS asks for screen and microphone access again after each rebuild.' >&2; identity=-; fi; \
		mkdir -p "$(APP)/Contents/MacOS" && \
		cp "$(APP_BINARY)" "$(APP)/Contents/MacOS/agent-annotate" && \
		cp Sources/Info.plist "$(APP)/Contents/Info.plist" && \
		codesign --force --sign "$$identity" "$(APP)"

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
	./$(FIXTURE) --shortcuts
	./$(FIXTURE) --history

fixture: fixture-binary
	@test -n "$(OUT)" || (echo 'Set OUT to the receipt directory.' >&2; exit 2)
	mkdir -p "$(OUT)"
	./$(FIXTURE) --export "$(OUT)/dock.png" > "$(OUT)/result.json.tmp"
	mv "$(OUT)/result.json.tmp" "$(OUT)/result.json"
	./$(FIXTURE) --export-settings "$(OUT)"

check: source-check bridge rust-check swift-check app-binary
	plutil -lint Sources/Info.plist
	./$(FIXTURE) --check-bundle-info Sources/Info.plist $(APP_BINARY)

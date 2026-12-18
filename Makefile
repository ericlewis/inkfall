# Apple Command Line Tools or Xcode provide the compiler, SDK and debugger.
unexport ELEVENLABS_API_KEY
SWIFT = /usr/bin/xcrun swift
SWIFTC = /usr/bin/xcrun swiftc -parse-as-library -package-name Inkfall -swift-version 5 -target arm64-apple-macosx14.0
BUILD = .build
ENGINES = Sources/InkfallCore/SpeechEngine.swift Sources/InkfallCore/AdapterCatalog.swift
CLI = inkfall InkfallCapture InkfallWatchdog SaySpeaker ElevenLabsSpeaker

.PHONY: all menu test
# SwiftPM builds the product and its helper executables. Stage them side by
# side for the launchers, optional adapters, and process-level tests.
all: PRODUCT = inkfall
menu: PRODUCT = InkfallMenu
all menu:
	@log=$$($(SWIFT) build -c release --product $(PRODUCT) 2>&1) || { printf '%s\n' "$$log" >&2; exit 1; }
	@/usr/bin/install -C -S -m 755 $(addprefix $(BUILD)/release/,$(sort $(CLI) $(PRODUCT))) $(BUILD)/

$(addprefix $(BUILD)/,$(CLI)): | all
$(BUILD)/InkfallMenu: | menu

# Build to a temporary path so a failed rebuild leaves the old binary usable.
define compile
	@mkdir -p "$(@D)"
	@set -e; tmp=$$(mktemp "$@.XXXXXX"); trap 'rm -f "$$tmp"' EXIT; \
	  $(SWIFTC) $(1) $(filter %.swift,$^) -o "$$tmp"; mv -f "$$tmp" "$@"
endef

TESTS = LauncherTests HeadphoneTests
TEST_BINS = $(addprefix $(BUILD)/,$(TESTS))
$(TEST_BINS): $(BUILD)/%: Tests/%.swift Makefile
	$(call compile,-warnings-as-errors)
$(BUILD)/HeadphoneTests: cmd/inkfall/HeadphoneOutput.swift
$(BUILD)/MockVoiceService: cmd/inkfall/Main.swift cmd/inkfall/Options.swift cmd/inkfall/Session.swift \
  cmd/inkfall/PlaybackRoute.swift Tests/mock_headphones.swift Sources/InkfallCore/LocalVoice.swift $(ENGINES) Makefile
	$(call compile,-warnings-as-errors)
$(BUILD)/LauncherTests: $(ENGINES) $(BUILD)/MockVoiceService
test: all $(TEST_BINS)
	@$(SWIFT) test
	@set -e; for binary in $(TEST_BINS); do echo "Running $$binary"; "$$binary"; done

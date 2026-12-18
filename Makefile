# Apple Command Line Tools or Xcode provide the compiler, SDK and debugger.
unexport ELEVENLABS_API_KEY
SWIFTC = /usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0
BUILD = .build
# Link against the selected developer tools. Keep both runtime locations
# so a prebuilt helper can run with either installation.
DEV_ROOT := $(shell /usr/bin/xcode-select -p)
CLT_ROOT := /Library/Developer/CommandLineTools
CLT_FRAMEWORKS := $(CLT_ROOT)/Library/PrivateFrameworks
ifeq ($(DEV_ROOT),$(CLT_ROOT))
LLDB_DIR := $(CLT_FRAMEWORKS)
LLDB_ALTERNATE := /Applications/Xcode.app/Contents/SharedFrameworks
else
LLDB_DIR := $(DEV_ROOT)/../SharedFrameworks
LLDB_ALTERNATE := $(CLT_FRAMEWORKS)
endif
LLDB_FLAGS = -cxx-interoperability-mode=default -Xcc -std=c++17 -I capture -I vendor/lldb/include \
	-F "$(LLDB_DIR)" -framework LLDB -Xlinker -rpath -Xlinker "$(LLDB_DIR)" \
	-Xlinker -rpath -Xlinker "$(LLDB_ALTERNATE)"
LLDB_HEADERS = capture/LLDB.h capture/module.modulemap $(wildcard vendor/lldb/include/lldb/*.h vendor/lldb/include/lldb/API/*.h)
CAPTURE = $(wildcard capture/*.swift)
ENGINES = shared/SpeechEngine.swift shared/AdapterCatalog.swift
CLI = $(addprefix $(BUILD)/,inkfall InkfallCapture InkfallWatchdog SaySpeaker ElevenLabsSpeaker)

.PHONY: all menu test test-debugger test-livekit
all: $(CLI)
menu: all $(BUILD)/InkfallMenu

# Build to a temporary path so a failed rebuild leaves the old binary usable.
define compile
	@mkdir -p "$(@D)"
	@set -e; tmp=$$(mktemp "$@.XXXXXX"); trap 'rm -f "$$tmp"' EXIT; \
	  $(SWIFTC) $(1) $(filter %.swift,$^) -o "$$tmp"; mv -f "$$tmp" "$@"
endef

$(BUILD)/inkfall: $(wildcard cmd/inkfall/*.swift) menu/LocalVoice.swift $(ENGINES) Makefile
	$(call compile,-O)
$(BUILD)/InkfallMenu: $(wildcard menu/*.swift) $(ENGINES) Makefile
	$(call compile,-O)
$(BUILD)/SaySpeaker: $(wildcard adapters/say/*.swift) menu/LocalVoice.swift $(ENGINES) Makefile
	$(call compile,-O)
$(BUILD)/ElevenLabsSpeaker: $(wildcard adapters/elevenlabs/*.swift) $(ENGINES) Makefile
	$(call compile,-O)
$(BUILD)/InkfallWatchdog: $(wildcard watchdog/*.swift) Makefile
	$(call compile,-O)
$(BUILD)/InkfallCapture: $(CAPTURE) $(LLDB_HEADERS) Makefile
	$(call compile,-O $(LLDB_FLAGS))

$(BUILD)/FixtureMeter.o: tests/FixtureMeter.s Makefile
	@mkdir -p "$(@D)"
	/usr/bin/xcrun clang -target arm64-apple-macosx14.0 -c $< -o $@
$(BUILD)/Fixture: tests/Fixture.swift $(BUILD)/FixtureMeter.o Makefile
	$(call compile,-Onone -module-name Fixture $(BUILD)/FixtureMeter.o)
$(BUILD)/DebuggerTests: $(filter-out capture/Main.swift,$(CAPTURE)) tests/DebuggerTests.swift $(LLDB_HEADERS) Makefile
	$(call compile,-O -D CAPTURE_TESTS $(LLDB_FLAGS))
test-debugger: $(BUILD)/DebuggerTests $(BUILD)/Fixture $(BUILD)/InkfallWatchdog
	@set -e; for mode in normal study voice voice-echo voice-invalid voice-flood voice-missing \
		voice-idle voice-finished voice-revoked voice-backlog parser sinks overflow invalid \
		cancel preflight unarmed setup watchdog idle stall; do $(BUILD)/DebuggerTests "$$mode"; done
test-livekit: $(BUILD)/DebuggerTests $(BUILD)/Fixture $(BUILD)/InkfallWatchdog
	@$(BUILD)/DebuggerTests livekit

TESTS = AdapterTests DiscoveryTests EventTests SentenceStudyTests LauncherTests SayTests ElevenLabsTests ElevenLabsVoicesTests ElevenLabsKeychainTests VoiceTests MonitorTests MenuTests WatchdogTests
TESTS += ElevenLabsPreviewTests PCMPlayerTests HeadphoneTests
TEST_BINS = $(addprefix $(BUILD)/,$(TESTS))
$(TEST_BINS): $(BUILD)/%: tests/%.swift Makefile
	$(call compile,-warnings-as-errors)
$(BUILD)/AdapterTests: $(ENGINES)
$(BUILD)/HeadphoneTests: cmd/inkfall/HeadphoneOutput.swift
$(BUILD)/MockVoiceService: cmd/inkfall/Main.swift cmd/inkfall/Options.swift cmd/inkfall/Session.swift \
  cmd/inkfall/PlaybackRoute.swift tests/mock_headphones.swift menu/LocalVoice.swift $(ENGINES) Makefile
	$(call compile,-warnings-as-errors)
$(BUILD)/LauncherTests: $(ENGINES) $(BUILD)/MockVoiceService
$(BUILD)/DiscoveryTests: capture/Discovery.swift capture/Verification.swift capture/VoiceWindow.swift $(BUILD)/InkfallCapture
$(BUILD)/EventTests $(BUILD)/SentenceStudyTests: capture/Events.swift capture/Trace.swift capture/SentenceStudy.swift
$(BUILD)/SayTests: adapters/say/SayStream.swift $(ENGINES)
$(BUILD)/PCMPlayerTests: adapters/elevenlabs/PCMPlayer.swift
$(BUILD)/VoiceTests: menu/LocalVoice.swift
$(BUILD)/MonitorTests: menu/SkydiveMonitor.swift
$(BUILD)/ElevenLabsVoicesTests: menu/ElevenLabsVoices.swift
$(BUILD)/ElevenLabsPreviewTests: menu/ElevenLabsPreview.swift menu/ElevenLabsVoices.swift
$(BUILD)/ElevenLabsKeychainTests: menu/ElevenLabsKeychain.swift
$(BUILD)/MenuTests: menu/MenuModel.swift menu/InkfallMenu.swift menu/ElevenLabsPicker.swift \
  menu/ElevenLabsPreview.swift menu/ElevenLabsVoices.swift menu/ElevenLabsKeychain.swift $(ENGINES)
$(BUILD)/WatchdogTests: watchdog/StallWatch.swift
$(BUILD)/MockElevenLabs: tests/mock_elevenlabs.swift adapters/elevenlabs/ElevenLabsStream.swift Makefile
	$(call compile,-warnings-as-errors)

$(BUILD)/VocaStreamTests: adapters/voca/tests/StreamTests.swift adapters/voca/VocaStream.swift Makefile
	$(call compile,-warnings-as-errors)

test: all $(TEST_BINS) $(BUILD)/MockElevenLabs $(BUILD)/VocaStreamTests
	@set -e; for binary in $(TEST_BINS); do echo "Running $$binary"; "$$binary"; done
	@$(BUILD)/VocaStreamTests

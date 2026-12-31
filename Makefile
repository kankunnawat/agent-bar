APP := dist/AgentBar.app
BIN := .build/release/AgentBar
CODESIGN_ID ?= AgentBar Dev

ZIP := dist/AgentBar.zip

.PHONY: app install zip clean test

test:
	swift test

SRC := $(shell find Sources -name '*.swift') Package.swift

# Command Line Tools builds record the deployment target as the SDK version, and
# macOS then draws the menu in its old style. Record the real SDK version.
MIN_MACOS := 14.0
SDK_VERSION = $(shell xcrun --show-sdk-version)

$(BIN): $(SRC) Makefile
	swift build -c release -Xlinker -platform_version -Xlinker macos \
		-Xlinker $(MIN_MACOS) -Xlinker $(SDK_VERSION)

app: $(BIN)
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp Packaging/Info.plist $(APP)/Contents/Info.plist
	cp $(BIN) $(APP)/Contents/MacOS/AgentBar
	mkdir -p $(APP)/Contents/Resources
	cp Packaging/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	@if security find-identity -v -p codesigning | grep -q "$(CODESIGN_ID)"; then \
		codesign --force --sign "$(CODESIGN_ID)" $(APP); \
		echo "Signed with '$(CODESIGN_ID)'"; \
	else \
		echo "warning: identity '$(CODESIGN_ID)' not found — ad-hoc signing." ; \
		echo "         run Packaging/make-signing-cert.sh once to stop keychain re-prompts."; \
		codesign --force --sign - $(APP); \
	fi
	@echo "Built $(APP)"

install: app
	rm -rf /Applications/AgentBar.app
	cp -R $(APP) /Applications/AgentBar.app
	# A bundle left in dist shows up in Spotlight as a second app.
	rm -rf $(APP)
	@echo "Installed /Applications/AgentBar.app"

zip: app
	rm -f $(ZIP)
	ditto -c -k --keepParent $(APP) $(ZIP)
	@echo "Created $(ZIP)"
	@echo "Receiver: move AgentBar.app to /Applications, then approve it once in"
	@echo "System Settings > Privacy & Security ('Open Anyway')."

clean:
	rm -rf .build dist

APP = dist/Keyfurl.app
CONTENTS = $(APP)/Contents
RESOURCES = $(CONTENTS)/Resources
SIGN_IDENTITY ?= -
ICLOUD_PROFILE ?=
ICLOUD_ENVIRONMENT ?= Production
TEAM_ID ?=
MEASURE_MODE ?= standard

.PHONY: app run verify test icons
app:
ifneq ($(strip $(ICLOUD_PROFILE)),)
	test "$(SIGN_IDENTITY)" != "-" && test -n "$(TEAM_ID)" && test -f "$(ICLOUD_PROFILE)"
	test "$(ICLOUD_ENVIRONMENT)" = Production || test "$(ICLOUD_ENVIRONMENT)" = Development
endif
	swift build -c release --product Keyfurl
	mkdir -p "$(CONTENTS)/MacOS" "$(RESOURCES)"
	cp "$$(swift build -c release --show-bin-path)/Keyfurl" "$(CONTENTS)/MacOS/Keyfurl"
	cp Info.plist "$(CONTENTS)/"
	cp Assets/Keyfurl.icns Assets/Brand/keyfurl-*.png "$(RESOURCES)/"
	cp Sources/KeyfurlCore/Resources/English.strings "$(RESOURCES)/"
ifneq ($(strip $(ICLOUD_PROFILE)),)
	cp "$(ICLOUD_PROFILE)" "$(CONTENTS)/embedded.provisionprofile"
	cp Keyfurl-iCloud.entitlements .build/Keyfurl.entitlements
	plutil -insert 'com\.apple\.developer\.team-identifier' -string "$(TEAM_ID)" .build/Keyfurl.entitlements
	plutil -insert 'com\.apple\.application-identifier' -string "$(TEAM_ID).app.keyfurl.Keyfurl" .build/Keyfurl.entitlements
	plutil -insert 'com\.apple\.developer\.icloud-container-environment' -string "$(ICLOUD_ENVIRONMENT)" .build/Keyfurl.entitlements
	codesign --force --sign "$(SIGN_IDENTITY)" --options runtime --entitlements .build/Keyfurl.entitlements "$(APP)"
else
	if test -f "$(CONTENTS)/embedded.provisionprofile"; then unlink "$(CONTENTS)/embedded.provisionprofile"; fi
	codesign --force --sign "$(SIGN_IDENTITY)" --options runtime "$(APP)"
endif

run: app
	open "$(APP)"

test:
	bash Scripts/Test.sh

verify: app
	plutil -lint "$(CONTENTS)/Info.plist" Keyfurl-iCloud.entitlements
	plutil -lint "$(RESOURCES)/English.strings"
	cmp Sources/KeyfurlCore/Resources/English.strings "$(RESOURCES)/English.strings"
	test -z "$$(find "$(CONTENTS)" \( -name '*.sh' -o -name '*.swift' -o -name 'WindowProbe*' -o -name 'Smoke' -o -name 'Measure' \) -print -quit)"
	test "$$(plutil -extract LSUIElement raw "$(CONTENTS)/Info.plist")" = true
	test "$$(plutil -extract LSMinimumSystemVersion raw "$(CONTENTS)/Info.plist")" = 14.0
	test -x "$(CONTENTS)/MacOS/Keyfurl"
	otool -l "$(CONTENTS)/MacOS/Keyfurl" | grep -E 'minos 14\.0$$'
	! otool -L "$(CONTENTS)/MacOS/Keyfurl" | grep -E 'XCTest|Testing\.framework'
	! nm -u "$(CONTENTS)/MacOS/Keyfurl" | grep -E '(_system$$|_popen$$|_posix_spawn|NSAppleScript|NSTask|_execv|Foundation.*ProcessC)'
	! grep -RE '^import (AppKit|SwiftUI|Carbon)' Sources/KeyfurlCore
	test -f "$(RESOURCES)/$$(plutil -extract CFBundleIconFile raw "$(CONTENTS)/Info.plist")"
	codesign --verify --strict --verbose=2 "$(APP)"
ifneq ($(strip $(ICLOUD_PROFILE)),)
	codesign -d --entitlements .build/Keyfurl.signed.plist "$(APP)"
	test "$$(plutil -extract 'com\.apple\.developer\.icloud-services.0' raw .build/Keyfurl.signed.plist)" = CloudDocuments
	test "$$(plutil -extract 'com\.apple\.developer\.ubiquity-container-identifiers.0' raw .build/Keyfurl.signed.plist)" = iCloud.app.keyfurl.Keyfurl
else
	test ! -e "$(CONTENTS)/embedded.provisionprofile"
endif
	swift Scripts/VerifyAssets.swift "$(RESOURCES)"

icons:
	swift Scripts/GenerateIcons.swift

.PHONY: smoke interaction
smoke:
	bash Scripts/Smoke.sh

interaction:
	bash Scripts/Smoke.sh interaction

.PHONY: measure
measure:
	swift build -c release --target KeyfurlCore
	mkdir -p .build/measure
	cp Assets/Brand/*.png .build/measure/
	bin="$$(swift build -c release --show-bin-path)" && \
	swiftc -O -whole-module-optimization -swift-version 5 -target "$$(uname -m)-apple-macosx14.0" \
	    -parse-as-library -I "$$bin/Modules" -I "$$bin" "$$bin"/KeyfurlCore.build/*.swift.o \
	    $$(find Sources/Keyfurl -name '*.swift' ! -name Application.swift) Scripts/Measure.swift -o .build/measure/Measure
	@set -o pipefail; .build/measure/Measure "$(MEASURE_MODE)" | while read -r stage pid; do \
	    echo "$$stage"; \
	    ps -p "$$pid" -o pid,%cpu,rss && vmmap -summary "$$pid" | grep 'Physical footprint:'; \
	done

PROJECT := Caprica.xcodeproj
SCHEME := Caprica
CONFIGURATION ?= Debug
DEVICE_DESTINATION_ID ?= 00008150-001E25C01A08401C
DEVICE_ID ?= BA4DD0AA-B2C6-5045-9E02-C04DB0F70963
DERIVED_DATA_PATH ?= /tmp/CapricaDeviceBuild
IPA_CONFIGURATION ?= Release
IPA_DERIVED_DATA_PATH ?= /tmp/CapricaIPABuild
RELEASE_TAG ?= sidestore
APP_PATH := $(DERIVED_DATA_PATH)/Build/Products/$(CONFIGURATION)-iphoneos/Caprica.app
BUNDLE_ID := com.ciebiada.Caprica

.PHONY: deploy build-device install-device launch-device ipa publish test

deploy: build-device install-device launch-device

build-device:
	xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration $(CONFIGURATION) \
		-destination 'platform=iOS,id=$(DEVICE_DESTINATION_ID)' \
		-derivedDataPath $(DERIVED_DATA_PATH) \
		-allowProvisioningUpdates \
		build

install-device:
	xcrun devicectl device install app \
		--device $(DEVICE_ID) \
		$(APP_PATH)

launch-device:
	xcrun devicectl device process launch \
		--device $(DEVICE_ID) \
		--terminate-existing \
		$(BUNDLE_ID)

ipa:
	python3 scripts/publish-sidestore.py \
		--ipa-only \
		--project $(PROJECT) \
		--scheme $(SCHEME) \
		--configuration $(IPA_CONFIGURATION) \
		--derived-data $(IPA_DERIVED_DATA_PATH) \
		--version "$(VERSION)" \
		--build-version "$(BUILD_VERSION)"

publish:
	python3 scripts/publish-sidestore.py \
		--project $(PROJECT) \
		--scheme $(SCHEME) \
		--configuration $(IPA_CONFIGURATION) \
		--derived-data $(IPA_DERIVED_DATA_PATH) \
		--tag "$(RELEASE_TAG)" \
		--version "$(VERSION)" \
		--build-version "$(BUILD_VERSION)" \
		--notes "$(NOTES)"

# Unit tests build the UIKit-free Org logic as a macOS Swift package (see
# Package.swift): no simulator, no app launch.
test:
	swift test

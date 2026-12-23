# People: every command a contributor, an agent and CI run (j23n/apple-ci, README.md).

SHELL := /bin/bash

PROJECT_SPEC := App/project.yml
XCODEPROJ := App/People.xcodeproj
SCHEME := People
PLATFORMS := ios mac
SWIFT_PACKAGES := .
# The project holds a copy of Package.resolved and lists every file, so it's
# written again when a folder gains or loses one.
PROJECT_INPUTS := Package.resolved $(shell find App/People -type d)
# The app itself has no tests. Its code is in the package.
TEST_APP_PLATFORMS := none
# The scripts build there too.
DERIVED_DATA := $(CURDIR)/build

include .apple-ci/apple.mk

.PHONY: help bootstrap test ci-linux ci-macos screenshots clean

help:
	@echo "make bootstrap   what a Mac needs, and the Xcode project"
	@echo "make test        the package's tests (Mac and Linux)"
	@echo "make build       the app for iPhone, iPad and Mac, unsigned"
	@echo "make screenshots a picture of every screen, with made-up people"
	@echo "make ci-linux | ci-macos   what CI runs, by hand only"

bootstrap: tools project

ifeq ($(shell uname),Linux)
# Automerge's core, which has no prebuilt version for Linux.
test: linux-core
.PHONY: linux-core
linux-core:
	Scripts/setup-linux.sh
endif
test: swift-test

ci-linux: test

ci-macos: test build

# Into screenshots/. The apps have their own bundle ID, so yours isn't touched.
screenshots:
	source Scripts/test-apps.sh && build_test_apps "Mac iPhone" && \
	  Scripts/screenshots.sh Mac "$$mac" screenshots && \
	  Scripts/screenshots.sh iPhone "$$mobile" screenshots && \
	  Scripts/screenshots.sh iPad "$$mobile" screenshots

clean:
	rm -rf $(XCODEPROJ) build logs screenshots

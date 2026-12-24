# PDF Desk: run `make install` to build the app and put it in /Applications.
# Use another folder with: make install PREFIX="$HOME/Applications"

PREFIX ?= /Applications
APP := PDF Desk.app

ifeq ($(strip $(PREFIX)),)
$(error PREFIX is empty; leave it out to use /Applications)
endif

.DEFAULT_GOAL := help
.PHONY: help build test install uninstall clean check-tools check-closed

help:
	@echo "make install     build PDF Desk and install it in $(PREFIX)"
	@echo "make uninstall   remove it from $(PREFIX)"
	@echo "make build       build it in this folder only"
	@echo "make test        run the tests"
	@echo "make clean       delete the built app from this folder"

check-tools:
	@[ "$$(uname)" = Darwin ] || { echo "PDF Desk only runs on macOS."; exit 1; }
	@[ "$$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "PDF Desk needs macOS 14 or later."; exit 1; }
	@xcode-select -p >/dev/null 2>&1 || { echo "Apple's Command Line Tools are needed. Run: xcode-select --install"; exit 1; }

# Replacing the app while it runs could lose unsaved pages.
check-closed:
	@! pgrep -x PDFDesk >/dev/null || { echo "PDF Desk is open. Quit it, then try again."; exit 1; }

build: check-tools
	@./build.sh

test: check-tools
	@./build.sh test

install: check-closed build
	@mkdir -p "$(PREFIX)"
	@rm -rf "$(PREFIX)/$(APP)"
	@ditto "$(APP)" "$(PREFIX)/$(APP)"
	@echo "Installed: $(PREFIX)/$(APP)"

uninstall: check-closed
	@rm -rf "$(PREFIX)/$(APP)"
	@echo "Removed: $(PREFIX)/$(APP)"

clean:
	@rm -rf "$(APP)"

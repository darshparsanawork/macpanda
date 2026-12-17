# MacPanda — developer shortcuts
.PHONY: install app build dev test demo release dmg uninstall clean icon

install:            ## Build from source, install to /Applications and launch
	@./install.sh

app:                ## Build build/MacPanda.app without installing
	@./install.sh --bundle-only

build:              ## Release build of the binary only
	swift build -c release

dev:                ## Debug build + run from the terminal (logs in this window)
	swift build && ./.build/debug/MacPanda

test: build         ## Headless self-test: tools, file ops, OCR, UI snapshots, memory → build/selftest/
	@"$$(swift build -c release --show-bin-path)/MacPanda" --selftest build/selftest

demo: build         ## Render the README animations from the real UI (demo data) → docs/images/demo-*.gif
	@"$$(swift build -c release --show-bin-path)/MacPanda" --demo build/demo
	@python3 scripts/make-gifs.py build/demo docs/images

release: app        ## Zip + DMG for a GitHub release → build/MacPanda.zip, build/MacPanda.dmg
	@cd build && rm -f MacPanda.zip && ditto -c -k --sequesterRsrc --keepParent MacPanda.app MacPanda.zip
	@rm -rf build/dmg && mkdir -p build/dmg && cp -R build/MacPanda.app build/dmg/ && ln -s /Applications build/dmg/Applications
	@rm -f build/MacPanda.dmg && hdiutil create -quiet -volname MacPanda -srcfolder build/dmg -ov -format UDZO build/MacPanda.dmg
	@rm -rf build/dmg && ls -lh build/MacPanda.zip build/MacPanda.dmg

dmg: release

uninstall:          ## Remove the app, prefs, permission entry; give ⌘⇧3/4/5 back to macOS
	@./uninstall.sh

clean:
	rm -rf .build build

icon:               ## Regenerate Resources/AppIcon.icns (needs python3 + Pillow)
	python3 tools/make_icon.py Resources/AppIcon.icns

.PHONY: build test install uninstall clean

build:
	@bash scripts/build.sh

test:
	@bash scripts/test.sh

install: build
	@bash scripts/install.sh

uninstall:
	@pluginkit -r "/Applications/MarkPeek.app/Contents/PlugIns/MarkPeekPreview.appex" 2>/dev/null || true
	@rm -rf "/Applications/MarkPeek.app"
	@qlmanage -r >/dev/null 2>&1 || true
	@echo "Removed /Applications/MarkPeek.app"

clean:
	@rm -rf build

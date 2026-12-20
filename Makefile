.PHONY: build test app install uninstall run-daemon clean

build:
	swift build -c release

test:
	swift test

app:
	./scripts/build-app.sh

# Builds and installs brisad (launchd) + the brisa CLI.
install: build
	sudo ./scripts/install-helper.sh .build/release

uninstall:
	sudo ./scripts/uninstall-helper.sh

# Run the daemon in the foreground (Ctrl+C returns the fans to macOS).
run-daemon: build
	sudo .build/release/brisad

clean:
	rm -rf .build build
